import AppKit
import Carbon.HIToolbox
import CaptureCore

/// A global shortcut (one per command). Carbon's hot keys need no permission and reach us
/// even while another app is in front.
final class HotKey {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void
    private static var all: [UInt32: HotKey] = [:]
    private static var nextID: UInt32 = 1
    private let id: UInt32

    enum Problem { case taken, failed }

    init(action: @escaping () -> Void) {
        self.action = action
        id = HotKey.nextID
        HotKey.nextID += 1
        HotKey.all[id] = self
        HotKey.installHandler()
    }

    /// Registers the shortcut (replacing the previous one). Returns a problem when another app already uses it.
    @discardableResult
    func register(_ shortcut: Shortcut?) -> Problem? {
        unregister()
        guard let shortcut else { return nil }
        let hotKeyID = EventHotKeyID(signature: OSType(0x4757_4350) /* 'GWCP' */, id: id)
        let status = RegisterEventHotKey(UInt32(shortcut.keyCode), HotKey.carbonModifiers(shortcut.modifiers), hotKeyID,
                                         GetApplicationEventTarget(), 0, &ref)
        if status == noErr { return nil }
        ref = nil
        return status == eventHotKeyExistsErr ? .taken : .failed
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
    }

    /// Unregisters and forgets this key for good.
    func dispose() {
        unregister()
        HotKey.all[id] = nil
    }

    var isRegistered: Bool { ref != nil }

    static func carbonModifiers(_ m: UInt) -> UInt32 {
        var c: UInt32 = 0
        if m & Shortcut.command != 0 { c |= UInt32(cmdKey) }
        if m & Shortcut.option != 0 { c |= UInt32(optionKey) }
        if m & Shortcut.shift != 0 { c |= UInt32(shiftKey) }
        if m & Shortcut.control != 0 { c |= UInt32(controlKey) }
        return c
    }

    private static var installed = false
    private static func installHandler() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hk)
            if let target = HotKey.all[hk.id] { DispatchQueue.main.async { target.action() } }
            return noErr
        }, 1, &spec, nil, nil)
    }

    /// Whether some other app's global shortcut, or a system one, already uses this key (registration test
    /// without keeping it). Used by the recorder to warn before saving.
    static func isTaken(_ s: Shortcut) -> Bool {
        var probe: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(s.keyCode), carbonModifiers(s.modifiers),
                                         EventHotKeyID(signature: OSType(0x4757_5052), id: 9999),
                                         GetApplicationEventTarget(), 0, &probe)
        if status == noErr, let probe { UnregisterEventHotKey(probe); return systemShortcuts.contains(where: { $0 == (s.keyCode, s.modifiers) }) }
        return true
    }

    /// Common macOS shortcuts that Carbon doesn't report as taken but that the user would lose.
    static let systemShortcuts: [(UInt16, UInt)] = [
        (49, Shortcut.command),                       // ⌘Space Spotlight
        (49, Shortcut.control),                       // ⌃Space input source
        (48, Shortcut.command),                       // ⌘Tab
        (9, Shortcut.command), (8, Shortcut.command), (7, Shortcut.command),   // ⌘V ⌘C ⌘X
        (20, Shortcut.command | Shortcut.shift), (21, Shortcut.command | Shortcut.shift), (23, Shortcut.command | Shortcut.shift),  // screenshots
    ]
}

/// The label of a key on the user's current keyboard layout (so a German user sees "Z" for the key that a US
/// layout calls "Y").
enum KeyLabel {
    static func label(keyCode: UInt16, fallback: String? = nil) -> String {
        if let special = specials[keyCode] { return special }
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return fallback ?? "?"
        }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        var dead: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = data.withUnsafeBytes { raw -> OSStatus in
            let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress!
            return UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &chars)
        }
        guard status == noErr, length > 0 else { return fallback ?? "?" }
        return String(utf16CodeUnits: chars, count: length).uppercased()
    }

    static let specials: [UInt16: String] = [
        36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 53: "⎋", 117: "⌦", 123: "←", 124: "→", 125: "↓", 126: "↑",
        115: "↖", 119: "↘", 116: "⇞", 121: "⇟", 122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
        98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12", 76: "⌤",
    ]

    /// Shortcut with its label refreshed for the layout in use now.
    static func refreshed(_ s: Shortcut?) -> Shortcut? {
        guard var s else { return nil }
        s.keyLabel = label(keyCode: s.keyCode, fallback: s.keyLabel)
        return s
    }
}
