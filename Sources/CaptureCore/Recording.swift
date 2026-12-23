import Foundation

/// Free-space rules for recordings: refuse to start when the disk is nearly full, warn when it's getting full, and
/// stop safely (keeping what was recorded) before it runs out.
public enum DiskGuard {
    public enum Verdict: Equatable { case ok, warn, refuse }
    public static let refuseBelow: Int64 = 512 * 1_000_000
    public static let warnBelow: Int64 = 2_000 * 1_000_000
    public static let stopBelow: Int64 = 300 * 1_000_000

    public static func beforeStart(free: Int64) -> Verdict {
        free < refuseBelow ? .refuse : free < warnBelow ? .warn : .ok
    }

    public static func mustStop(free: Int64) -> Bool { free < stopBelow }

    /// About how many minutes fit in `free` bytes at `mbPerMinute`.
    public static func minutesLeft(free: Int64, mbPerMinute: Double) -> Int {
        guard mbPerMinute > 0 else { return Int.max }
        return Int(Double(free - stopBelow) / 1_000_000 / mbPerMinute)
    }
}

/// Animated GIF choices.
public struct GIFOptions: Codable, Equatable, Sendable {
    public var fps = 12
    /// Longest side in pixels (0 = as recorded).
    public var maxWidth = 800
    public init() {}

    /// Frame times (seconds) for a video `duration` long.
    public func frameTimes(duration: Double) -> [Double] {
        guard duration > 0, fps > 0 else { return [] }
        let step = 1 / Double(fps)
        return stride(from: 0, to: duration, by: step).map { $0 }
    }

    /// GIF frame delays are in hundredths of a second; most viewers slow anything under 2 down to 10.
    public var frameDelay: Double { max(0.02, (100 / Double(max(1, fps))).rounded() / 100) }
}

/// A file name for a recording that was cut short (the app or the Mac stopped mid-recording), so it can be found
/// and recovered at the next start.
public enum PartialRecording {
    public static let suffix = ".partial.mov"

    public static func partialName(for finalName: String) -> String { "." + finalName + suffix }

    /// The name to give a recovered file, or nil if `fileName` isn't a partial recording.
    public static func recoveredName(_ fileName: String) -> String? {
        guard fileName.hasPrefix("."), fileName.hasSuffix(suffix) else { return nil }
        let core = fileName.dropFirst().dropLast(suffix.count)
        return core.isEmpty ? nil : core + " (recovered).mov"
    }
}

/// Keys pressed while recording, as shown on screen: "⌘⇧4", "⌥←", "Return".
public enum KeyCaption {
    public static func caption(characters: String, keyCode: UInt16, command: Bool, option: Bool, control: Bool, shift: Bool) -> String {
        let named: [UInt16: String] = [36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 53: "Esc", 117: "⌦", 123: "←", 124: "→", 125: "↓", 126: "↑",
                                      115: "Home", 119: "End", 116: "Page Up", 121: "Page Down", 76: "⌤"]
        var mods = ""
        if control { mods += "⌃" }
        if option { mods += "⌥" }
        if shift && (command || control || option || named[keyCode] != nil) { mods += "⇧" }
        if command { mods += "⌘" }
        let key = named[keyCode] ?? (command || control || option ? characters.uppercased() : characters)
        return mods + key
    }

    /// Plain typing is shown as the words typed; a shortcut is shown on its own.
    public static func isShortcut(command: Bool, control: Bool, option: Bool, keyCode: UInt16) -> Bool {
        command || control || [36, 48, 51, 53, 117, 123, 124, 125, 126].contains(keyCode) || (option && keyCode >= 123)
    }
}
