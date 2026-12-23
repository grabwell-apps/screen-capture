import Foundation

/// How grabbed text is laid out and what goes on the clipboard.
public enum TextLines: String, Codable, CaseIterable, Sendable {
    case keep, paragraphs, oneLine
    public var title: String {
        switch self {
        case .keep: return "Keep line breaks"
        case .paragraphs: return "Join lines into paragraphs"
        case .oneLine: return "All on one line"
        }
    }
}

public enum TextCopyFormat: String, Codable, CaseIterable, Sendable {
    case plain, json
    public var title: String { self == .plain ? "Plain text" : "JSON with positions" }
}

/// A web page to send grabbed text to; `{text}` is replaced by the text (encoded for a web address).
public struct WebService: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var url: String
    public init(_ name: String, _ url: String) { self.name = name; self.url = url }

    public static let defaults: [WebService] = [
        WebService("Translate", "https://translate.google.com/?sl=auto&tl=en&op=translate&text={text}"),
        WebService("DeepL", "https://www.deepl.com/translator#auto/en/{text}"),
        WebService("Search", "https://www.google.com/search?q={text}"),
        WebService("DuckDuckGo", "https://duckduckgo.com/?q={text}"),
    ]

    /// The address for `text`, or nil when the address isn't a web address.
    public func address(for text: String) -> URL? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+#?/")
        let encoded = String(text.prefix(4000)).addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        let s = url.replacingOccurrences(of: "{text}", with: encoded)
        guard let u = URL(string: s), let scheme = u.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return nil }
        return u
    }
}

public enum TextOutput {
    /// The text from recognised lines in the chosen layout.
    public static func text(_ lines: [RecognizedLine], mode: TextLines) -> String {
        switch mode {
        case .keep: return TextLayout.text(from: lines, keepLineBreaks: true)
        case .paragraphs: return TextLayout.text(from: lines, keepLineBreaks: false)
        case .oneLine:
            return TextLayout.text(from: lines, keepLineBreaks: false)
                .split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                .joined(separator: " ")
        }
    }

    /// Lines with their places (points of the picture, top-left origin) and any code contents, as JSON.
    public static func json(_ lines: [RecognizedLine], codes: [String], scale: Double) -> String {
        struct Line: Encodable { let text: String; let x: Int; let y: Int; let width: Int; let height: Int }
        struct Out: Encodable { let lines: [Line]; let codes: [String] }
        let s = max(scale, 0.0001)
        let out = Out(lines: lines.map { Line(text: $0.text, x: Int(($0.x / s).rounded()), y: Int(($0.y / s).rounded()),
                                               width: Int(($0.width / s).rounded()), height: Int(($0.height / s).rounded())) },
                      codes: codes)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]
        return (try? enc.encode(out)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    /// Wraps the text with a template: `{text}` is the text, `{date}` and `{time}` now. No `{text}`: text added at the end.
    public static func applying(template: String, to text: String, now: Date = Date()) -> String {
        let t = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t != "{text}" else { return text }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        let date = df.string(from: now)
        df.dateFormat = "HH:mm"
        let time = df.string(from: now)
        let filled = template.replacingOccurrences(of: "{date}", with: date).replacingOccurrences(of: "{time}", with: time)
        return filled.contains("{text}") ? filled.replacingOccurrences(of: "{text}", with: text) : filled + text
    }

    /// Web links in the text (written out or bare like "example.com/page"), in order, without repeats.
    public static func links(in text: String) -> [URL] {
        guard let d = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        var out: [URL] = []
        for m in d.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let u = m.url, let s = u.scheme?.lowercased(), s == "http" || s == "https", !out.contains(u) else { continue }
            out.append(u)
        }
        return out
    }
}

/// Commands other apps, scripts and the Shortcuts app can send with a `grabwell-capture://` address.
/// Example: `open "grabwell-capture://capture/area"`.
public enum URLCommand: Equatable, Sendable {
    case command(Command)
    case stopRecording
    case openEditor(path: String)
    case grabTextFromFile(path: String)
    case editRecording(path: String)
    case settings

    public static let scheme = "grabwell-capture"

    /// Every address understood, with what it does (shown in Settings › Automation).
    public static let reference: [(String, String)] = [
        ("capture/area", "Capture an area or window"),
        ("capture/screen", "Capture the screen"),
        ("capture/all-screens", "Capture all screens"),
        ("capture/last", "Capture the last area again"),
        ("capture/delayed", "Capture after a delay"),
        ("capture/scrolling", "Scrolling capture"),
        ("capture/all-in-one", "All-in-One capture"),
        ("text", "Grab text from an area"),
        ("text/last", "Grab text from the last area again"),
        ("text?file=/path/picture.png", "Grab text from a picture file"),
        ("record", "Start (or stop) recording"),
        ("record/gif", "Record a GIF"),
        ("record/audio", "Record sound only"),
        ("record/pause", "Pause or resume recording"),
        ("record/stop", "Stop recording"),
        ("edit?file=/path/picture.png", "Open a picture in the editor"),
        ("edit-recording?file=/path/video.mp4", "Open a recording in the recording editor"),
        ("history", "Show the capture history"),
        ("pin", "Pin the last screenshot"),
        ("colour", "Pick a colour"),
        ("measure", "Measure"),
        ("draw", "Draw on the screen (while recording)"),
        ("settings", "Open Settings"),
    ]

    /// Reads an address; nil when it isn't one of ours or isn't understood.
    public static func parse(_ url: URL) -> URLCommand? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        let parts = ([url.host ?? ""] + url.pathComponents.filter { $0 != "/" }).filter { !$0.isEmpty }.map { $0.lowercased() }
        let file = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "file" }?.value
        let path = file.map { ($0 as NSString).expandingTildeInPath }
        switch parts {
        case ["capture"], ["capture", "area"]: return .command(.captureRegion)
        case ["capture", "screen"]: return .command(.captureScreen)
        case ["capture", "all-screens"]: return .command(.captureAllScreens)
        case ["capture", "last"]: return .command(.captureLastRegion)
        case ["capture", "delayed"]: return .command(.captureDelayed)
        case ["capture", "scrolling"]: return .command(.scrollingCapture)
        case ["capture", "all-in-one"]: return .command(.allInOne)
        case ["text"]: return path.map { .grabTextFromFile(path: $0) } ?? .command(.grabText)
        case ["text", "last"]: return .command(.repeatTextGrab)
        case ["record"]: return .command(.record)
        case ["record", "gif"]: return .command(.recordGIF)
        case ["record", "audio"]: return .command(.recordAudio)
        case ["record", "pause"]: return .command(.pauseRecording)
        case ["record", "stop"]: return .stopRecording
        case ["edit"]: return path.map { .openEditor(path: $0) }
        case ["edit-recording"]: return path.map { .editRecording(path: $0) }
        case ["history"]: return .command(.showHistory)
        case ["pin"]: return .command(.pinLast)
        case ["colour"], ["color"]: return .command(.pickColour)
        case ["measure"]: return .command(.measure)
        case ["draw"]: return .command(.drawOnScreen)
        case ["settings"]: return .settings
        default: return nil
        }
    }
}
