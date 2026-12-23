import Foundation

/// One capture in the history: a screenshot, a recording or a text grab.
public struct HistoryItem: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable { case screenshot, recording, text }

    public var id: UUID
    public var kind: Kind
    public var date: Date
    /// The file (the user's saved file, or the app's own copy for clipboard-only captures).
    public var file: String?
    /// Whether `file` is the app's own copy (it may delete it); never true for the user's saved files.
    public var ownsFile: Bool
    public var thumbnail: String?
    /// Grabbed text, or text found in a screenshot (for searching).
    public var text: String
    public var width: Int
    public var height: Int
    public var bytes: Int64
    public var seconds: Double
    public var app: String?
    public var favourite: Bool
    public var tags: [String]
    /// The link after an upload, and the link that deletes it again (when the service gives one).
    public var link: String? = nil
    public var deletionLink: String? = nil

    public init(id: UUID = UUID(), kind: Kind, date: Date = Date(), file: String? = nil, ownsFile: Bool = false,
                thumbnail: String? = nil, text: String = "", width: Int = 0, height: Int = 0, bytes: Int64 = 0,
                seconds: Double = 0, app: String? = nil, favourite: Bool = false, tags: [String] = []) {
        self.id = id; self.kind = kind; self.date = date; self.file = file; self.ownsFile = ownsFile
        self.thumbnail = thumbnail; self.text = text; self.width = width; self.height = height; self.bytes = bytes
        self.seconds = seconds; self.app = app; self.favourite = favourite; self.tags = tags
    }

    public var fileURL: URL? { file.map { URL(fileURLWithPath: $0) } }
    public var title: String {
        if kind == .text { return String(text.split(separator: "\n").first ?? "") }
        return fileURL?.lastPathComponent ?? (kind == .screenshot ? "Screenshot" : "Recording")
    }
}

public enum HistoryFilter: String, CaseIterable, Sendable { case all, screenshots, recordings, text, favourites }

/// The capture history: a list kept newest first, saved as JSON. Searching looks at names, apps, tags and the text
/// in or of each capture; every word must match (in any order, ignoring case and accents).
public struct HistoryStore: Sendable {
    public private(set) var items: [HistoryItem] = []
    public init(items: [HistoryItem] = []) { self.items = items.sorted { $0.date > $1.date } }

    public static func decode(_ data: Data?) -> HistoryStore {
        guard let data else { return HistoryStore() }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return HistoryStore(items: (try? d.decode([HistoryItem].self, from: data)) ?? [])
    }

    public func encoded() -> Data {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return (try? e.encode(items)) ?? Data("[]".utf8)
    }

    public mutating func add(_ item: HistoryItem) {
        items.removeAll { $0.id == item.id }
        items.insert(item, at: 0)
        items.sort { $0.date > $1.date }
    }

    public mutating func update(_ id: UUID, _ change: (inout HistoryItem) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i])
    }

    @discardableResult
    public mutating func remove(_ ids: Set<UUID>) -> [HistoryItem] {
        let gone = items.filter { ids.contains($0.id) }
        items.removeAll { ids.contains($0.id) }
        return gone
    }

    /// Items that should go: older than `keepDays` (0 = keep for ever) or beyond `maxItems`, favourites always kept.
    public func expired(now: Date = Date(), keepDays: Int, maxItems: Int) -> [HistoryItem] {
        var out: [HistoryItem] = []
        var kept = 0
        for item in items {
            if item.favourite { continue }
            let tooOld = keepDays > 0 && now.timeIntervalSince(item.date) > Double(keepDays) * 86_400
            if tooOld || (maxItems > 0 && kept >= maxItems) { out.append(item) } else { kept += 1 }
        }
        return out
    }

    public func search(_ query: String, filter: HistoryFilter = .all) -> [HistoryItem] {
        let words = HistoryStore.fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        return items.filter { item in
            switch filter {
            case .all: break
            case .screenshots: if item.kind != .screenshot { return false }
            case .recordings: if item.kind != .recording { return false }
            case .text: if item.kind != .text { return false }
            case .favourites: if !item.favourite { return false }
            }
            guard !words.isEmpty else { return true }
            let hay = HistoryStore.fold([item.title, item.app ?? "", item.text, item.tags.joined(separator: " ")].joined(separator: " "))
            return words.allSatisfy { hay.contains($0) }
        }
    }

    public struct Stats: Equatable, Sendable {
        public var screenshots = 0, recordings = 0, texts = 0
        public var bytes: Int64 = 0
        public var recordedSeconds = 0.0
    }

    public var stats: Stats {
        var s = Stats()
        for i in items {
            switch i.kind {
            case .screenshot: s.screenshots += 1
            case .recording: s.recordings += 1; s.recordedSeconds += i.seconds
            case .text: s.texts += 1
            }
            s.bytes += i.bytes
        }
        return s
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}
