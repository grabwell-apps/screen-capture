import AppKit
import CaptureCore

/// macOS's own screenshot settings and keys, read (and, with the user's click, changed) so the app can help:
/// copy every ⌘⇧3/⌘⇧4 screenshot to the clipboard the moment it's saved, and switch off the floating thumbnail
/// that holds the file back for about five seconds.
enum MacScreenshotSettings {
    static let domain = "com.apple.screencapture" as CFString

    /// The folder macOS saves screenshots in (Desktop unless changed).
    static var folder: URL {
        if let path = CFPreferencesCopyAppValue("location" as CFString, domain) as? String, !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
    }

    /// Whether the floating thumbnail is on (macOS's default).
    static var showsThumbnail: Bool {
        (CFPreferencesCopyAppValue("show-thumbnail" as CFString, domain) as? Bool) ?? true
    }

    static func setShowsThumbnail(_ on: Bool) {
        if System.selfTest { return System.record("macOS thumbnail \(on)") }
        CFPreferencesSetAppValue("show-thumbnail" as CFString, on as CFBoolean, domain)
        CFPreferencesAppSynchronize(domain)
    }

    /// Which of macOS's screenshot keys are switched on (System Settings › Keyboard › Keyboard Shortcuts › Screenshots).
    static var systemKeys: [(String, Bool)] {
        let hotkeys = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, "com.apple.symbolichotkeys" as CFString) as? [String: Any]
        func enabled(_ id: String) -> Bool { ((hotkeys?[id] as? [String: Any])?["enabled"] as? Bool) ?? true }
        return [("⌘⇧3", enabled("28")), ("⌘⇧4", enabled("30")), ("⌘⇧5", enabled("184"))]
    }
}

/// Watches macOS's screenshot folder and copies each new screenshot to the clipboard as soon as macOS finishes
/// writing it. Unlike a Folder Action, it starts with the app (at login), needs no script, and copies the picture
/// at once.
final class SystemScreenshotWatcher {
    private var source: DispatchSourceFileSystemObject?
    private var fd: Int32 = -1
    private var seen: Set<String> = []
    private var folder: URL?
    let handle: (URL) -> Void
    /// Any new file, not only pictures (watched upload folders).
    var anyFile = false

    init(handle: @escaping (URL) -> Void) { self.handle = handle }

    var isRunning: Bool { source != nil }

    func start(folder: URL) {
        stop()
        self.folder = folder
        seen = Set(currentFiles(in: folder).map(\.lastPathComponent))
        fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename], queue: .main)
        s.setEventHandler { [weak self] in self?.scan() }
        s.setCancelHandler { [fd] in close(fd) }
        s.resume()
        source = s
    }

    func stop() {
        source?.cancel()
        source = nil
    }

    private func currentFiles(in folder: URL) -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        if anyFile { return all.filter { !$0.hasDirectoryPath } }
        return all.filter { ["png", "jpg", "jpeg", "heic", "tiff", "pdf"].contains($0.pathExtension.lowercased()) }
    }

    private func scan() {
        guard let folder else { return }
        for f in currentFiles(in: folder) where !seen.contains(f.lastPathComponent) {
            seen.insert(f.lastPathComponent)
            waitUntilComplete(f)
        }
    }

    /// macOS writes the file, then renames it into place; wait until its size stops changing (at most 3 s).
    private func waitUntilComplete(_ url: URL, tries: Int = 0, lastSize: Int64 = -1) {
        let size = Shrinker.size(url)
        if size > 0 && size == lastSize || tries >= 30 { return handle(url) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.waitUntilComplete(url, tries: tries + 1, lastSize: size) }
    }
}
