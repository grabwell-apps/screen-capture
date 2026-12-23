import Foundation

/// File names from a pattern. Tokens: {date} 2026-12-20, {time} 14.05.09, {year} {month} {day} {hour} {minute}
/// {second}, {app} the app in front, {counter} a number that goes up each time, {random} six letters and digits.
/// Characters that can't appear in a file name are replaced; an empty result falls back to the default.
public enum FileNaming {
    public static let tokens = ["{date}", "{time}", "{year}", "{month}", "{day}", "{hour}", "{minute}", "{second}",
                                "{app}", "{counter}", "{random}"]

    public static func name(pattern: String, date: Date = Date(), app: String? = nil, counter: Int = 1,
                            random: () -> String = { randomToken() }) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents(in: .current, from: date)
        func two(_ v: Int?) -> String { String(format: "%02d", v ?? 0) }
        let year = String(format: "%04d", c.year ?? 0)
        var s = pattern
        let values: [(String, String)] = [
            ("{date}", "\(year)-\(two(c.month))-\(two(c.day))"),
            ("{time}", "\(two(c.hour)).\(two(c.minute)).\(two(c.second))"),
            ("{year}", year), ("{month}", two(c.month)), ("{day}", two(c.day)),
            ("{hour}", two(c.hour)), ("{minute}", two(c.minute)), ("{second}", two(c.second)),
            ("{app}", app ?? "Screen"), ("{counter}", String(counter)),
        ]
        for (token, value) in values { s = s.replacingOccurrences(of: token, with: value) }
        while let r = s.range(of: "{random}") { s.replaceSubrange(r, with: random()) }
        return sanitized(s)
    }

    /// Removes characters macOS or other systems reject in names (/ and :), control characters and leading dots;
    /// trims spaces; keeps the name to 200 characters.
    public static func sanitized(_ s: String) -> String {
        var out = String(s.unicodeScalars.map { u -> Character in
            if u == "/" || u == ":" { return "-" }
            if CharacterSet.controlCharacters.contains(u) { return " " }
            return Character(u)
        })
        out = out.trimmingCharacters(in: .whitespaces)
        while out.hasPrefix(".") { out.removeFirst() }
        if out.isEmpty { out = "Capture" }
        return String(out.prefix(200))
    }

    /// `folder/name.ext`, or `name 2.ext`, `name 3.ext`… when taken.
    public static func uniqueURL(folder: URL, name: String, ext: String, exists: (URL) -> Bool = {
        FileManager.default.fileExists(atPath: $0.path)
    }) -> URL {
        var url = folder.appendingPathComponent(name).appendingPathExtension(ext)
        var n = 2
        while exists(url) {
            url = folder.appendingPathComponent("\(name) \(n)").appendingPathExtension(ext)
            n += 1
        }
        return url
    }

    public static func randomToken() -> String {
        let chars = Array("abcdefghijkmnpqrstuvwxyz23456789")
        return String((0..<6).map { _ in chars.randomElement()! })
    }
}
