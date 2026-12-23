import Foundation

/// One line of recognised text with its box, in a top-left coordinate space (any unit).
public struct RecognizedLine: Equatable, Sendable {
    public var text: String
    public var x: Double, y: Double, width: Double, height: Double
    public init(text: String, x: Double, y: Double, width: Double, height: Double) {
        self.text = text; self.x = x; self.y = y; self.width = width; self.height = height
    }
    var midY: Double { y + height / 2 }
}

/// Puts recognised lines back into reading order: rows top to bottom, pieces of the same row left to right (with a
/// wide gap kept as a tab, so table columns survive a paste into a spreadsheet), and a blank line where the gap
/// between rows is clearly bigger than the text (a new paragraph). With `keepLineBreaks` off, the lines of a
/// paragraph are joined into one, and a word broken with a hyphen at the end of a line is put back together.
public enum TextLayout {
    public static func text(from lines: [RecognizedLine], keepLineBreaks: Bool) -> String {
        let lines = lines.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !lines.isEmpty else { return "" }

        // Group into rows: a line joins a row when its middle falls within the row's vertical extent.
        var rows: [[RecognizedLine]] = []
        for line in lines.sorted(by: { $0.midY < $1.midY }) {
            if let i = rows.indices.last, let first = rows[i].first,
               abs(line.midY - first.midY) < min(line.height, first.height) * 0.5 {
                rows[i].append(line)
            } else {
                rows.append([line])
            }
        }
        let heights = lines.map(\.height).sorted()
        let typical = heights[heights.count / 2]

        var paragraphs: [[String]] = [[]]
        var previousBottom: Double?
        for row in rows {
            let pieces = row.sorted { $0.x < $1.x }
            var rowText = pieces[0].text
            for (a, b) in zip(pieces, pieces.dropFirst()) {
                let gap = b.x - (a.x + a.width)
                rowText += (gap > typical * 1.5 ? "\t" : " ") + b.text
            }
            let top = pieces.map(\.y).min()!
            if let bottom = previousBottom, top - bottom > typical * 0.9, !paragraphs[paragraphs.count - 1].isEmpty {
                paragraphs.append([])
            }
            paragraphs[paragraphs.count - 1].append(rowText.trimmingCharacters(in: .whitespaces))
            previousBottom = pieces.map { $0.y + $0.height }.max()!
        }

        return paragraphs.map { p in keepLineBreaks ? p.joined(separator: "\n") : unwrap(p) }.joined(separator: "\n\n")
    }

    /// Joins a paragraph's lines into one: "exam-" + "ple" → "example" (only between lower-case letters, so
    /// "e-" + "Mail" and "2020-" + "2021" keep their hyphen), otherwise a space.
    static func unwrap(_ lines: [String]) -> String {
        var out = ""
        for line in lines {
            if out.isEmpty { out = line; continue }
            if out.hasSuffix("-"), out.count >= 2,
               out.dropLast().last?.isLowercase == true, line.first?.isLowercase == true {
                out.removeLast()
                out += line
            } else {
                out += " " + line
            }
        }
        return out
    }
}
