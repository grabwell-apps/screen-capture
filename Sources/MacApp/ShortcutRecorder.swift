import AppKit
import CaptureCore
import SwiftUI

/// A field that records a keyboard shortcut. Click it, then press the keys; Esc cancels; the × clears it.
/// It shows the key as the user's own layout labels it.
struct ShortcutField: View {
    @Binding var shortcut: Shortcut?
    /// Whether a shortcut must include ⌘, ⌥ or ⌃ (global shortcuts must; popup keys may be ⌥ only).
    var requireModifier = true
    /// Returns a warning to show for a new shortcut (e.g. "already used by another app"), or nil.
    var check: (Shortcut) -> String? = { _ in nil }
    @State private var warning: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                RecorderRepresentable(shortcut: $shortcut, requireModifier: requireModifier) { new in
                    warning = check(new)
                }
                .frame(width: 130, height: 22)
                Button { shortcut = nil; warning = nil } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .disabled(shortcut == nil)
                    .accessibilityLabel(L("Clear shortcut"))
                    .help(L("Clear shortcut"))
            }
            if let warning { Text(warning).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

private struct RecorderRepresentable: NSViewRepresentable {
    @Binding var shortcut: Shortcut?
    let requireModifier: Bool
    let recorded: (Shortcut) -> Void

    func makeNSView(context: Context) -> RecorderView {
        let v = RecorderView()
        v.onRecord = { s in shortcut = s; recorded(s) }
        v.requireModifier = requireModifier
        v.shortcut = shortcut
        return v
    }

    func updateNSView(_ v: RecorderView, context: Context) {
        v.onRecord = { s in shortcut = s; recorded(s) }
        v.requireModifier = requireModifier
        v.shortcut = shortcut
    }
}

final class RecorderView: NSView {
    var shortcut: Shortcut? { didSet { needsDisplay = true; setAccessibilityValue(text) } }
    var onRecord: (Shortcut) -> Void = { _ in }
    var requireModifier = true
    private var recording = false { didSet { needsDisplay = true } }

    override var acceptsFirstResponder: Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { L("Shortcut") }
    override func accessibilityPerformPress() -> Bool { window?.makeFirstResponder(self); recording = true; return true }

    private var text: String {
        if recording { return L("Type shortcut…") }
        return KeyLabel.refreshed(shortcut)?.display ?? L("None")
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5)
        (recording ? NSColor.controlAccentColor.withAlphaComponent(0.15) : NSColor.controlBackgroundColor).setFill()
        path.fill()
        (recording ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
        path.stroke()
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12),
                                                     .foregroundColor: shortcut == nil && !recording ? NSColor.secondaryLabelColor : NSColor.labelColor]
        let s = text as NSString
        let size = s.size(withAttributes: attrs)
        s.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attrs)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        recording = true
    }

    override func resignFirstResponder() -> Bool { recording = false; return true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording else { return false }
        keyDown(with: event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard recording else { return super.keyDown(with: event) }
        let m = UInt(event.modifierFlags.rawValue) & Shortcut.mask
        if event.keyCode == 53, m == 0 { recording = false; return }   // Esc cancels
        let isFunctionKey = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111].contains(Int(event.keyCode))
        if requireModifier && !isFunctionKey && (m & ~Shortcut.shift) == 0 { NSSound.beep(); return }
        if !requireModifier && m == 0 && !isFunctionKey && event.keyCode != 49 { NSSound.beep(); return }
        let label = KeyLabel.label(keyCode: event.keyCode, fallback: event.charactersIgnoringModifiers?.uppercased())
        let s = Shortcut(keyCode: event.keyCode, modifiers: m, keyLabel: label)
        recording = false
        shortcut = s
        onRecord(s)
    }
}
