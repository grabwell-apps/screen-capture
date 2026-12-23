import AVFoundation
import AppKit
import CaptureCore

/// Keeps the capture history on disk: an index (JSON), small thumbnails, and the app's own copies of captures that
/// were only copied (never saved), so they can still be found, copied again or pinned. The user's saved files are
/// only referenced, never deleted by expiry.
final class HistoryKeeper: ObservableObject {
    @Published private(set) var store: HistoryStore
    let folder: URL
    private let model: AppModel
    private let queue = DispatchQueue(label: "history", qos: .utility)

    init(model: AppModel, folder: URL) {
        self.model = model
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder.appendingPathComponent("thumbs"), withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: folder.appendingPathComponent("files"), withIntermediateDirectories: true)
        store = HistoryStore.decode(try? Data(contentsOf: folder.appendingPathComponent("index.json")))
    }

    private var enabled: Bool { model.settings.historyEnabled }

    private func save() {
        let data = store.encoded()
        let url = folder.appendingPathComponent("index.json")
        queue.async { try? data.write(to: url, options: .atomic) }
    }

    // MARK: Adding

    func addScreenshot(_ image: CGImage, file: URL?, app: String?) {
        guard enabled else { return }
        let id = UUID()
        var item = HistoryItem(id: id, kind: .screenshot, file: file?.path, width: image.width, height: image.height,
                               bytes: file.map { Shrinker.size($0) } ?? 0, app: app)
        let thumbs = folder.appendingPathComponent("thumbs"), files = folder.appendingPathComponent("files")
        let indexText = model.settings.historyIndexText
        let languages = model.settings.textLanguages
        if file == nil, let data = ImageFile.encode(image, format: .png, quality: 1, scale: 1) {
            let own = files.appendingPathComponent("\(id.uuidString).png")
            try? data.write(to: own)
            item.file = own.path
            item.ownsFile = true
            item.bytes = Int64(data.count)
        }
        item.thumbnail = writeThumbnail(image, to: thumbs.appendingPathComponent("\(id.uuidString).jpg"))
        store.add(item)
        prune()
        save()
        // Words in the picture, for searching (in the background, at low priority).
        if indexText {
            queue.async { [weak self] in
                guard let r = try? TextRecognizer.recognize(image, languages: languages, readCodes: true) else { return }
                let text = TextRecognizer.text(r, keepLineBreaks: false)
                guard !text.isEmpty else { return }
                DispatchQueue.main.async {
                    self?.store.update(id) { $0.text = String(text.prefix(5000)) }
                    self?.save()
                }
            }
        }
    }

    func addText(_ text: String, image: CGImage?) {
        guard enabled else { return }
        let id = UUID()
        var item = HistoryItem(id: id, kind: .text, text: text)
        if let image { item.thumbnail = writeThumbnail(image, to: folder.appendingPathComponent("thumbs/\(id.uuidString).jpg")) }
        store.add(item)
        prune()
        save()
    }

    func addRecording(_ url: URL, seconds: Double, thumbnail: NSImage?) {
        guard enabled else { return }
        let id = UUID()
        var item = HistoryItem(id: id, kind: .recording, file: url.path, bytes: Shrinker.size(url), seconds: seconds)
        if let cg = thumbnail?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            item.width = cg.width; item.height = cg.height
            item.thumbnail = writeThumbnail(cg, to: folder.appendingPathComponent("thumbs/\(id.uuidString).jpg"))
        }
        store.add(item)
        prune()
        save()
    }

    private func writeThumbnail(_ image: CGImage, to url: URL) -> String? {
        let longest = max(image.width, image.height)
        let small = longest > 480 ? image.scaled(by: 480 / CGFloat(longest)) : image
        guard let data = ImageFile.encode(small, format: .jpeg, quality: 0.75, scale: 1) else { return nil }
        return (try? data.write(to: url)) != nil ? url.path : nil
    }

    // MARK: Changing

    /// Notes the link an upload gave (for the item, or every item showing that file).
    func setLink(_ link: String, deletion: String?, id: UUID? = nil, file: URL? = nil) {
        for item in store.items where item.id == id || (file != nil && item.file == file?.path) {
            store.update(item.id) { $0.link = link; $0.deletionLink = deletion }
        }
        save()
    }

    var lastUpload: HistoryItem? { store.items.first { $0.link != nil } }

    func toggleFavourite(_ id: UUID) {
        store.update(id) { $0.favourite.toggle() }
        save()
    }

    /// Removes items from the history. With `deleteFiles`, the user's files go to the Trash too (they can be put
    /// back); the app's own copies and thumbnails are always removed.
    func remove(_ ids: Set<UUID>, deleteFiles: Bool) {
        for item in store.remove(ids) { discardFiles(of: item, userFilesToTrash: deleteFiles) }
        save()
    }

    func clearAll() {
        remove(Set(store.items.filter { !$0.favourite }.map(\.id)), deleteFiles: false)
    }

    /// Applies "keep for N days" and "at most N items". Only the app's own copies are deleted.
    func prune() {
        let gone = store.expired(keepDays: model.settings.historyKeepDays, maxItems: model.settings.historyMaxItems)
        guard !gone.isEmpty else { return }
        store.remove(Set(gone.map(\.id)))
        for item in gone { discardFiles(of: item, userFilesToTrash: false) }
        save()
    }

    private func discardFiles(of item: HistoryItem, userFilesToTrash: Bool) {
        let fm = FileManager.default
        if let t = item.thumbnail { try? fm.removeItem(atPath: t) }
        guard let f = item.fileURL else { return }
        if item.ownsFile { try? fm.removeItem(at: f) } else if userFilesToTrash {
            if System.selfTest { System.record("trash \(f.lastPathComponent)") } else { try? fm.trashItem(at: f, resultingItemURL: nil) }
        }
    }

    /// Adds every picture and video in a folder (newest last) without copying them.
    func importFolder(_ url: URL) -> Int {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles]) else { return 0 }
        var count = 0
        for f in names {
            let ext = f.pathExtension.lowercased()
            let date = (try? f.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
            if ["png", "jpg", "jpeg", "heic", "gif", "tiff"].contains(ext),
               let src = CGImageSourceCreateWithURL(f as CFURL, nil),
               let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                        kCGImageSourceThumbnailMaxPixelSize: 480] as CFDictionary) {
                let id = UUID()
                let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
                store.add(HistoryItem(id: id, kind: .screenshot, date: date, file: f.path,
                                      thumbnail: writeThumbnail(thumb, to: folder.appendingPathComponent("thumbs/\(id.uuidString).jpg")),
                                      width: props?[kCGImagePropertyPixelWidth] as? Int ?? 0, height: props?[kCGImagePropertyPixelHeight] as? Int ?? 0,
                                      bytes: Shrinker.size(f)))
                count += 1
            } else if ["mov", "mp4", "m4v"].contains(ext) {
                store.add(HistoryItem(kind: .recording, date: date, file: f.path, bytes: Shrinker.size(f)))
                count += 1
            }
        }
        prune()
        save()
        return count
    }

    // MARK: Using

    /// Puts an item back on the clipboard: the picture, the text, or the recording's file.
    @discardableResult
    func copy(_ item: HistoryItem) -> Bool {
        switch item.kind {
        case .text: return Clipboard.copyText(item.text)
        case .recording: return item.fileURL.map { Clipboard.copyFile($0) } ?? false
        case .screenshot:
            guard let image = loadImage(item) else { return false }
            return Clipboard.copyImage(image)
        }
    }

    func loadImage(_ item: HistoryItem) -> CGImage? {
        guard let f = item.fileURL, let src = CGImageSourceCreateWithURL(f as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    /// After the editor saved over a file: a new thumbnail and size for every entry showing that file.
    func refreshThumbnail(forFile url: URL, image: CGImage) {
        let thumbs = folder.appendingPathComponent("thumbs")
        for item in store.items where item.file == url.path {
            let thumb = writeThumbnail(image, to: thumbs.appendingPathComponent("\(item.id.uuidString)-\(Int(Date().timeIntervalSince1970)).jpg"))
            if let old = item.thumbnail, old != thumb { try? FileManager.default.removeItem(atPath: old) }
            store.update(item.id) { $0.thumbnail = thumb; $0.width = image.width; $0.height = image.height; $0.bytes = Shrinker.size(url) }
        }
        save()
    }

    var lastRecording: URL? {
        store.items.lazy.filter { $0.kind == .recording }.compactMap(\.fileURL)
            .first { FileManager.default.fileExists(atPath: $0.path) && RecordingEditorWindowController.canEdit($0) }
    }
    var lastScreenshot: HistoryItem? { store.items.first { $0.kind == .screenshot && $0.fileURL.map { FileManager.default.fileExists(atPath: $0.path) } == true } }
}
