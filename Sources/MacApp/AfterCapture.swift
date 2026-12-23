import AppKit
import CaptureCore

/// What happens after a screenshot (ShareX calls these "after capture tasks"): copy to the clipboard, save a file,
/// play the shutter sound, show the preview card. The clipboard comes first and at once; the file is written in
/// the background, so the user can paste immediately.
final class AfterCapture {
    let model: AppModel
    /// Where files go when the user wants a file on the clipboard but has saving switched off.
    let scratchFolder: URL
    private var counter = 0
    /// Every screenshot, once done (for the history): the picture, the user's saved file if any, the app.
    var onCaptured: ((CGImage, URL?, String?) -> Void)?
    /// The preview's Pin button.
    var onPin: ((CGImage, CGFloat) -> Void)?
    /// The preview's Edit button: the picture, its scale and the saved file (if any).
    var onEdit: ((CGImage, CGFloat, URL?) -> Void)?
    /// Copy Text in the notice.
    var onCopyText: ((CGImage) -> Void)?
    /// Upload in the notice (only when an upload destination is chosen).
    var onUpload: ((CGImage, URL?) -> Void)?
    var uploadAvailable: () -> Bool = { false }
    private let saveQueue = DispatchQueue(label: "save", qos: .userInitiated)

    init(model: AppModel, scratchFolder: URL) {
        self.model = model
        self.scratchFolder = scratchFolder
    }

    struct Outcome { var copied = false; var file: URL?; var error: String? }

    private let redactQueue = DispatchQueue(label: "redact", qos: .userInitiated)

    /// Handles one screenshot. `done` runs on the main thread when the file (if any) is written.
    ///
    /// With "hide sensitive information" on, the text is read first and nothing is copied or saved until it's
    /// covered; if it can't be read, nothing is copied at all and the user is asked to check the picture.
    func handle(_ captured: CGImage, scale: CGFloat, appName: String?, done: ((Outcome) -> Void)? = nil) {
        let s = model.settings
        let image = s.saveAtPointSize && scale > 1 ? captured.scaled(by: 1 / scale) : captured
        let fileScale = s.saveAtPointSize ? 1 : scale
        guard s.autoRedact else {
            return deliver(beautified(image, scale: fileScale), fileScale: fileScale, appName: appName, note: nil, done: done)
        }
        redactQueue.async {
            let found = try? Redaction.find(in: image, scale: fileScale, kinds: Set(s.redactKinds))
            DispatchQueue.main.async {
                guard let found else {
                    System.play(.failed)
                    Toast.show(ToastContent(image: NSImage(cgImage: image, size: .zero), title: L("Not copied: hiding sensitive information didn't work"),
                                            detail: L("The text couldn't be read, so the picture may still show private details. Check it in the editor before sharing."),
                                            isError: true, actions: [(L("Edit"), { [weak self] in self?.onEdit?(image, fileScale, nil) })]), seconds: 15)
                    done?(Outcome(copied: false, file: nil, error: "redaction unavailable"))
                    return
                }
                var covered = image
                if !found.isEmpty {
                    var doc = EditorDocument(size: CGSize(width: CGFloat(image.width) / fileScale, height: CGFloat(image.height) / fileScale), scale: Double(fileScale))
                    doc.annotations = Redaction.marks(for: found, style: s.redactStyle)
                    covered = EditorRenderer(base: image, scale: fileScale).flattened(doc) ?? image
                }
                self.deliver(self.beautified(covered, scale: fileScale), fileScale: fileScale, appName: appName,
                             note: found.isEmpty ? nil : String(format: L("Hidden: %@"), Redaction.summary(found)), done: done)
            }
        }
    }

    /// The picture on the chosen background, when every screenshot should get one.
    func beautified(_ image: CGImage, scale: CGFloat) -> CGImage {
        let s = model.settings
        guard s.beautifyEveryCapture else { return image }
        var b = s.backdrop
        b.enabled = true
        var doc = EditorDocument(size: CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale), scale: Double(scale))
        doc.backdrop = b
        return EditorRenderer(base: image, scale: scale).flattened(doc) ?? image
    }

    private func deliver(_ image: CGImage, fileScale: CGFloat, appName: String?, note: String?, done: ((Outcome) -> Void)?) {
        let s = model.settings
        var outcome = Outcome()
        let report: (Outcome) -> Void = { [weak self] o in
            self?.onCaptured?(image, s.saveScreenshot ? o.file : nil, appName)
            done?(o)
        }

        if s.copyScreenshot && s.clipboardContent == .image {
            outcome.copied = Clipboard.copyImage(image)
        }
        if s.playSound { System.play(.shutter) }

        let needsFile = s.saveScreenshot || (s.copyScreenshot && s.clipboardContent != .image)
        guard needsFile else {
            finish(outcome, image: image, scale: fileScale, note: note, done: report)
            return
        }
        counter += 1
        let folder = s.saveScreenshot ? expandedFolder(s.screenshotFolder) : scratchFolder
        let name = FileNaming.name(pattern: s.screenshotName, app: appName, counter: counter)
        let format = s.imageFormat, quality = s.jpegQuality
        saveQueue.async {
            var url: URL?
            var error: String?
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let target = FileNaming.uniqueURL(folder: folder, name: name, ext: format.fileExtension)
                guard let data = ImageFile.encode(image, format: format, quality: quality, scale: fileScale) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                try data.write(to: target, options: .atomic)
                url = target
            } catch let e {
                error = String(format: L("Couldn't save the screenshot in %@: %@"), folder.path, e.localizedDescription)
            }
            DispatchQueue.main.async {
                outcome.file = url
                outcome.error = error
                if s.copyScreenshot, let url, s.clipboardContent != .image {
                    outcome.copied = s.clipboardContent == .both ? Clipboard.copyImage(image, fileURL: url) : Clipboard.copyFile(url)
                }
                self.finish(outcome, image: image, scale: fileScale, note: note, done: report)
            }
        }
    }

    private func finish(_ o: Outcome, image: CGImage, scale: CGFloat, note: String?, done: ((Outcome) -> Void)?) {
        let s = model.settings
        // Also open it in a chosen app (an image editor, an uploader…).
        if !s.afterCaptureOpenWith.isEmpty, let f = o.file, s.saveScreenshot {
            System.open([f], with: URL(fileURLWithPath: s.afterCaptureOpenWith))
        }
        let failedCopy = s.copyScreenshot && !o.copied
        if o.error != nil || failedCopy {
            System.play(.failed)
            var lines: [String] = []
            if failedCopy { lines.append(L("The clipboard didn't take the picture. Try again; if it keeps happening, restart the app.")) }
            if let e = o.error { lines.append(e) }
            Toast.show(ToastContent(image: NSImage(cgImage: image, size: .zero), title: L("Something went wrong"),
                                    detail: lines.joined(separator: "\n"), file: o.file, isError: true), seconds: 10)
        } else if s.showPreview {
            let title: String
            switch (o.copied, o.file != nil && s.saveScreenshot) {
            case (true, true): title = L("Copied and saved")
            case (true, false): title = L("Copied to the clipboard")
            case (false, true): title = L("Saved")
            default: title = L("Captured")
            }
            var actions: [(String, () -> Void)] = []
            if let f = o.file, s.saveScreenshot {
                actions.append((L("Show in Finder"), { System.reveal(f) }))
            }
            if !s.copyScreenshot { actions.append((L("Copy"), { Clipboard.copyImage(image) })) }
            if let onEdit { actions.append((L("Edit"), { onEdit(image, scale, s.saveScreenshot ? o.file : nil) })) }
            if let onPin { actions.append((L("Pin"), { onPin(image, scale) })) }
            if let onCopyText { actions.append((L("Copy Text"), { onCopyText(image) })) }
            if let onUpload, uploadAvailable() { actions.append((L("Upload"), { onUpload(image, s.saveScreenshot ? o.file : nil) })) }
            let detail = s.saveScreenshot ? (o.file?.lastPathComponent ?? "") : "\(image.width) × \(image.height)"
            Toast.show(ToastContent(image: NSImage(cgImage: image, size: .zero), title: title,
                                    detail: note.map { $0 + "\n" + detail } ?? detail,
                                    file: o.file, actions: actions), seconds: s.previewSeconds)
        }
        done?(o)
    }
}
