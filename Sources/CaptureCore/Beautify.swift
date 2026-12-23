import CoreGraphics
import Foundation

/// A background behind a screenshot: colour or gradient, space around it, rounded corners, a shadow, a shape for a
/// social site, and an optional watermark.
public struct Backdrop: Codable, Equatable, Sendable {
    public enum Fill: String, Codable, CaseIterable, Sendable { case gradient, solid, matched, transparent }
    public enum Ratio: String, Codable, CaseIterable, Sendable {
        case auto, square, r4x3, r3x2, r16x9, r9x16, twitter, linkedin, facebook, instagram, instagramPortrait, youtube

        public var title: String {
            switch self {
            case .auto: return "Fit the picture"
            case .square: return "1:1"
            case .r4x3: return "4:3"
            case .r3x2: return "3:2"
            case .r16x9: return "16:9"
            case .r9x16: return "9:16 (stories)"
            case .twitter: return "X / Twitter post (1200 × 675)"
            case .linkedin: return "LinkedIn post (1200 × 627)"
            case .facebook: return "Facebook post (1200 × 630)"
            case .instagram: return "Instagram square (1080 × 1080)"
            case .instagramPortrait: return "Instagram portrait (1080 × 1350)"
            case .youtube: return "YouTube thumbnail (1280 × 720)"
            }
        }

        /// Width ÷ height, or nil to fit the picture.
        public var aspect: Double? {
            if let s = pixelSize { return Double(s.width / s.height) }
            switch self {
            case .square: return 1
            case .r4x3: return 4.0 / 3
            case .r3x2: return 3.0 / 2
            case .r16x9: return 16.0 / 9
            case .r9x16: return 9.0 / 16
            default: return nil
            }
        }

        /// The exact pixel size a site wants, when it has one.
        public var pixelSize: CGSize? {
            switch self {
            case .twitter: return CGSize(width: 1200, height: 675)
            case .linkedin: return CGSize(width: 1200, height: 627)
            case .facebook: return CGSize(width: 1200, height: 630)
            case .instagram: return CGSize(width: 1080, height: 1080)
            case .instagramPortrait: return CGSize(width: 1080, height: 1350)
            case .youtube: return CGSize(width: 1280, height: 720)
            default: return nil
            }
        }
    }
    public enum Corner: String, Codable, CaseIterable, Sendable { case bottomRight, bottomLeft, topRight, topLeft, bottomCentre }

    public var enabled = false
    public var fill = Fill.gradient
    public var from = Backdrop.gradients[0].1
    public var to = Backdrop.gradients[0].2
    public var gradientAngle = 135.0
    /// Space around the picture, in points.
    public var padding = 48.0
    public var cornerRadius = 12.0
    /// Shadow softness (0 = none).
    public var shadow = 24.0
    public var border = false
    public var ratio = Ratio.auto
    public var watermark = ""
    public var watermarkCorner = Corner.bottomRight

    public init() {}

    /// Named gradients (from, to).
    public static let gradients: [(String, RGBA, RGBA)] = [
        ("Dusk", RGBA(0.42, 0.36, 0.91), RGBA(0.93, 0.36, 0.62)),
        ("Ocean", RGBA(0.13, 0.55, 0.95), RGBA(0.18, 0.85, 0.80)),
        ("Peach", RGBA(1.0, 0.62, 0.45), RGBA(1.0, 0.84, 0.55)),
        ("Forest", RGBA(0.16, 0.55, 0.38), RGBA(0.62, 0.86, 0.45)),
        ("Night", RGBA(0.10, 0.12, 0.22), RGBA(0.30, 0.22, 0.45)),
        ("Mist", RGBA(0.86, 0.89, 0.95), RGBA(0.97, 0.97, 0.99)),
        ("Sunset", RGBA(0.98, 0.36, 0.30), RGBA(0.99, 0.69, 0.25)),
        ("Mint", RGBA(0.62, 0.95, 0.85), RGBA(0.80, 0.90, 1.0)),
    ]

    /// Where the picture goes on the background, and how big the background is, in points.
    public func layout(content: CGSize) -> (canvas: CGSize, content: CGRect) {
        guard enabled else { return (content, CGRect(origin: .zero, size: content)) }
        var w = content.width + padding * 2, h = content.height + padding * 2
        // Grow the background (never shrink the picture) to reach the chosen shape.
        if let a = ratio.aspect {
            if w / h < a { w = h * a } else { h = w / a }
        }
        let canvas = CGSize(width: w.rounded(.up), height: h.rounded(.up))
        let origin = CGPoint(x: ((canvas.width - content.width) / 2).rounded(), y: ((canvas.height - content.height) / 2).rounded())
        return (canvas, CGRect(origin: origin, size: content))
    }

    /// The scale to apply to the finished picture so a site's exact size comes out (nil: keep the size).
    public func outputScale(canvasPixels: CGSize) -> Double? {
        guard enabled, let target = ratio.pixelSize, canvasPixels.width > 0 else { return nil }
        return Double(target.width / canvasPixels.width)
    }

    /// A background colour that suits a picture whose edge averages `edge`: a deeper or lighter shade of it.
    public static func matched(edge: RGBA) -> (RGBA, RGBA) {
        let lum = 0.299 * edge.r + 0.587 * edge.g + 0.114 * edge.b
        func mix(_ c: RGBA, _ t: Double, _ k: Double) -> RGBA { RGBA(c.r + (t - c.r) * k, c.g + (t - c.g) * k, c.b + (t - c.b) * k) }
        // Light pictures get a soft darker tone, dark pictures a lighter one, so the edge stays visible.
        return lum > 0.5 ? (mix(edge, 0.25, 0.35), mix(edge, 0.1, 0.5)) : (mix(edge, 1, 0.3), mix(edge, 1, 0.5))
    }
}

/// Finds things that shouldn't be shared in recognised text: e-mail addresses, card numbers, IP addresses and
/// keys or tokens. Each match is a range of the line.
public enum SensitiveText {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case email, card, ip, key
        public var title: String {
            switch self {
            case .email: return "E-mail addresses"
            case .card: return "Card numbers"
            case .ip: return "IP addresses"
            case .key: return "Keys, tokens and passwords"
            }
        }
    }

    public struct Match: Equatable {
        public let kind: Kind
        public let range: Range<String.Index>
        public let text: String
    }

    private static let patterns: [(Kind, NSRegularExpression)] = [
        (.email, try! NSRegularExpression(pattern: #"[A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,}"#, options: .caseInsensitive)),
        (.card, try! NSRegularExpression(pattern: #"\b(?:\d[ \-]?){12,18}\d\b"#)),
        (.ip, try! NSRegularExpression(pattern: #"\b(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)\b"#)),
        // Well-known key shapes, then long mixed strings after "key", "token", "secret" or "password".
        (.key, try! NSRegularExpression(pattern: #"\b(?:sk|pk|rk)[-_](?:live|test|proj|ant)?[-_]?[A-Za-z0-9_\-]{16,}|\bgh[pousr]_[A-Za-z0-9]{20,}|\bAKIA[0-9A-Z]{16}\b|\bxox[abpr]-[A-Za-z0-9\-]{10,}|\bAIza[0-9A-Za-z_\-]{30,}|\beyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{5,}"#)),
        (.key, try! NSRegularExpression(pattern: #"(?i)(?:api[_ -]?key|token|secret|password|passwd|pwd)\s*[:=]\s*\S{6,}"#)),
    ]

    public static func find(in line: String, kinds: Set<Kind> = Set(Kind.allCases)) -> [Match] {
        var out: [Match] = []
        let ns = line as NSString
        for (kind, re) in patterns where kinds.contains(kind) {
            for m in re.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                guard let r = Range(m.range, in: line) else { continue }
                let text = String(line[r])
                if kind == .card, !luhn(text) { continue }
                if kind == .key, text.contains(where: { $0 == ":" || $0 == "=" }), let sep = text.firstIndex(where: { $0 == ":" || $0 == "=" }) {
                    // Hide only the value after "password:" and the like.
                    let after = text[text.index(after: sep)...].drop(while: { $0 == " " })
                    if let start = line.range(of: after, range: r) { out.append(Match(kind: kind, range: start, text: String(after))) }
                    continue
                }
                out.append(Match(kind: kind, range: r, text: text))
            }
        }
        // Overlaps (a key inside a longer key match) are kept once, the longest.
        return out.sorted { $0.range.lowerBound < $1.range.lowerBound }.reduce(into: []) { acc, m in
            if let last = acc.last, last.range.overlaps(m.range) {
                if line.distance(from: m.range.lowerBound, to: m.range.upperBound) > line.distance(from: last.range.lowerBound, to: last.range.upperBound) {
                    acc[acc.count - 1] = m
                }
            } else {
                acc.append(m)
            }
        }
    }

    /// The card-number checksum, so dates, phone numbers and order numbers aren't mistaken for cards.
    public static func luhn(_ s: String) -> Bool {
        let digits = s.compactMap(\.wholeNumberValue)
        guard (13...19).contains(digits.count) else { return false }
        var sum = 0
        for (i, d) in digits.reversed().enumerated() {
            if i % 2 == 1 { let x = d * 2; sum += x > 9 ? x - 9 : x } else { sum += d }
        }
        return sum % 10 == 0
    }

    /// How strong a blur radius or pixel block must be so that text this tall can't be read back (points).
    public static func strengthFloor(textHeight: Double, kind: AnnotationKind) -> Double {
        guard textHeight > 0 else { return 0 }
        return kind == .pixelate ? (textHeight * 0.7).rounded(.up) : (textHeight * 0.55).rounded(.up)
    }
}
