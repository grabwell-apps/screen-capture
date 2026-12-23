import AppKit

/// Everything that reaches outside the app: the clipboard, sounds, opening files, folders and System Settings.
/// While the self-test runs it uses a private pasteboard and only records the rest, so tests never touch the
/// user's clipboard, screen or other apps.
enum System {
    static var selfTest = false
    static private(set) var recorded: [String] = []
    static func record(_ s: String) { recorded.append(s) }
    static func resetRecorded() { recorded = [] }

    /// The clipboard: the real one, or a private pasteboard during the self-test.
    static var pasteboard: NSPasteboard = .general

    static func open(_ url: URL) {
        if selfTest { return record("open \(url.isFileURL ? url.lastPathComponent : url.absoluteString)") }
        NSWorkspace.shared.open(url)
    }

    /// Opens files in a chosen app (Open With). Nothing is run but the app itself, with the files.
    static func open(_ urls: [URL], with app: URL) {
        if selfTest { return record("open \(urls.map(\.lastPathComponent).joined(separator: ",")) with \(app.lastPathComponent)") }
        NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            guard let error else { return }
            DispatchQueue.main.async {
                Toast.show(ToastContent(symbol: "exclamationmark.triangle", title: String(format: L("Couldn't open it in %@"), app.deletingPathExtension().lastPathComponent),
                                        detail: error.localizedDescription, isError: true), seconds: 8)
            }
        }
    }

    static func reveal(_ url: URL) {
        if selfTest { return record("reveal \(url.lastPathComponent)") }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    enum Pane: String {
        case screenRecording = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        case microphone = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        case camera = "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera"
        case accessibility = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        case keyboardShortcuts = "x-apple.systempreferences:com.apple.Keyboard-Settings.extension?Shortcuts"
        case loginItems = "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
    }

    static func open(_ pane: Pane) {
        if selfTest { return record("open pane \(pane)") }
        if let url = URL(string: pane.rawValue) { NSWorkspace.shared.open(url) }
    }

    enum Sound {
        case shutter, done, failed
        var path: String? {
            let dir = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/"
            switch self {
            case .shutter: return dir + "Screen Capture.aif"
            case .done: return nil
            case .failed: return nil
            }
        }
        var fallback: String { self == .failed ? "Basso" : self == .done ? "Glass" : "Tink" }
    }

    private static var playing: [NSSound] = []
    static func play(_ sound: Sound) {
        if selfTest { return record("sound \(sound)") }
        let s = sound.path.flatMap { FileManager.default.fileExists(atPath: $0) ? NSSound(contentsOfFile: $0, byReference: true) : nil }
            ?? NSSound(named: NSSound.Name(sound.fallback))
        guard let s else { return }
        playing.append(s)
        s.play()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { playing.removeAll { $0 === s } }
    }
}

func L(_ s: String) -> String { NSLocalizedString(s, comment: "") }

/// The product name from Info.plist (set by build-app.sh from branding.env).
var appName: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Grabwell Capture"
}
