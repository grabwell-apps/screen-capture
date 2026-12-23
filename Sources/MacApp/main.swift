import AppKit
import CaptureCore

// Grabwell Capture: screenshots that are on the clipboard and in a file the moment you let go, text grabbed from
// anything on screen, and screen recordings in small files.
//
//   --selftest        run the off-screen self-test (private pasteboard, scratch settings and folders) and quit
//   --snapshot <dir>  draw the windows into PNG files off screen and quit
//   --shrink <file>…  make each video smaller with the current recording setting (next to the original) and quit

let args = CommandLine.arguments
let app = NSApplication.shared
app.setActivationPolicy(.accessory)

if args.contains("--selftest") {
    System.selfTest = true
    exit(SelfTest.run() ? 0 : 1)
}
if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
    System.selfTest = true
    Snapshot.run(to: URL(fileURLWithPath: args[i + 1]))
    exit(0)
}

if let i = args.firstIndex(of: "--shrink") {
    let model = AppModel()
    let files = args[(i + 1)...].map { URL(fileURLWithPath: $0) }
    var failures = 0
    for f in files {
        let sem = DispatchSemaphore(value: 0)
        let started = Date()
        Task {
            do {
                let r = try await Shrinker().shrink(f, to: Shrinker.outputURL(for: f, container: model.settings.container),
                                                    encoding: model.settings.encoding, container: model.settings.container) { _ in }
                print("\(f.lastPathComponent): \(formatBytes(r.before)) → \(formatBytes(r.after)) in \(Int(Date().timeIntervalSince(started))) s: \(r.output.path)")
            } catch {
                failures += 1
                print("\(f.lastPathComponent): \(error.localizedDescription)")
            }
            sem.signal()
        }
        sem.wait()
    }
    exit(failures == 0 ? 0 : 1)
}

/// Only one copy at a time: a second launch hands over to the running one and quits.
if let bundleID = Bundle.main.bundleIdentifier,
   NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).contains(where: { $0.processIdentifier != getpid() }) {
    exit(0)
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var controller: AppController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "app.grabwell.capture").appendingPathComponent("Clipboard files")
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "app.grabwell.capture").appendingPathComponent("History")
        controller = AppController(model: AppModel(), scratchFolder: caches, historyFolder: support)
        controller.start()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if url.scheme?.lowercased() == URLCommand.scheme { controller.handleURL(url) }
            else if url.isFileURL, url.pathExtension.lowercased() == "sxcu" { controller.installUploader(url) }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        controller.openSettings()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Finish a recording properly rather than leaving a broken file.
        guard controller.isRecording else { return .terminateNow }
        // Waits for the file to be finished (an MP4 rewrite or a GIF can take a moment); a minute at most. Anything
        // left unfinished is recovered at the next start.
        var replied = false
        let reply = { if !replied { replied = true; NSApp.reply(toApplicationShouldTerminate: true) } }
        controller.stopRecording(then: reply)
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: reply)
        return .terminateLater
    }
}

/// No menu bar is shown (the app lives in the menu bar icon), but an Edit menu gives text fields and the editor
/// their usual ⌘Z, ⌘X, ⌘C, ⌘V and ⌘A.
func installEditMenu() {
    let main = NSMenu()
    let editItem = NSMenuItem(title: L("Edit"), action: nil, keyEquivalent: "")
    let edit = NSMenu(title: L("Edit"))
    edit.addItem(withTitle: L("Undo"), action: Selector(("undo:")), keyEquivalent: "z")
    let redo = edit.addItem(withTitle: L("Redo"), action: Selector(("redo:")), keyEquivalent: "z")
    redo.keyEquivalentModifierMask = [.command, .shift]
    edit.addItem(.separator())
    edit.addItem(withTitle: L("Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: L("Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: L("Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: L("Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    editItem.submenu = edit
    main.addItem(editItem)
    NSApp.mainMenu = main
}
installEditMenu()

let delegate = AppDelegate()
app.delegate = delegate
app.run()
