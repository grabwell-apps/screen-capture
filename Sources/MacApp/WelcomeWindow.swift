import AppKit
import CaptureCore
import SwiftUI

/// Getting Started: shown at the first launch and whenever a capture needs the Screen Recording permission. It
/// lists the shortcuts and checks the permission.
final class WelcomeWindowController {
    private var window: NSWindow?
    let controller: AppController
    init(controller: AppController) { self.controller = controller }

    func show() {
        if System.selfTest { return System.record("welcome") }
        if window == nil {
            let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 520, height: 460), styleMask: [.titled, .closable],
                             backing: .buffered, defer: false)
            w.title = String(format: L("Getting Started with %@"), appName)
            w.contentView = NSHostingView(rootView: WelcomeView(model: controller.model, close: { [weak self] in self?.window?.orderOut(nil) },
                                                                settings: { [weak self] in self?.controller.openSettings() }))
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

struct WelcomeView: View {
    @ObservedObject var model: AppModel
    let close: () -> Void
    let settings: () -> Void

    private func key(_ c: Command) -> String { KeyLabel.refreshed(model.settings.shortcut(c))?.display ?? L("no shortcut") }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(appName).font(.largeTitle.weight(.semibold))
            VStack(alignment: .leading, spacing: 12) {
                row("camera.viewfinder", L("Screenshot"), key(.captureRegion),
                    L("Drag an area or click a window. It's on the clipboard the moment you let go, and saved as a file too."))
                row("text.viewfinder", L("Grab Text"), key(.grabText),
                    L("Drag over any text, even in a picture or video. The text is copied, ready to paste."))
                row("record.circle", L("Record"), key(.record),
                    L("Choose an area and record it into a small file. Press the shortcut again to stop."))
                row("arrow.down.right.and.arrow.up.left", L("Shrink a Video"), L("menu bar"),
                    L("Make an existing recording much smaller (from the menu bar icon)."))
            }
            Divider()
            PermissionRow()
            Spacer(minLength: 0)
            HStack {
                Button(L("Settings…"), action: settings)
                Spacer()
                Button(L("Done"), action: close).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    private func row(_ symbol: String, _ title: String, _ key: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.title2).foregroundStyle(Color.accentColor).frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(title).font(.headline)
                    Text(key).font(.callout).padding(.horizontal, 6).padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.15)))
                }
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
