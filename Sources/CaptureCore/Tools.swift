import CoreGraphics
import Foundation

/// How a picked colour is copied.
public enum ColourFormat: String, Codable, CaseIterable, Sendable {
    case hex, hexPlain, rgb, rgba01, hsl, swiftUI, nsColor, css

    public var title: String {
        switch self {
        case .hex: return "#RRGGBB"
        case .hexPlain: return "RRGGBB"
        case .rgb: return "rgb(r, g, b)"
        case .rgba01: return "0–1 values"
        case .hsl: return "hsl(h, s%, l%)"
        case .swiftUI: return "SwiftUI Color"
        case .nsColor: return "NSColor"
        case .css: return "CSS variable"
        }
    }

    public func format(_ c: RGBA) -> String {
        let r = Int((c.r * 255).rounded()), g = Int((c.g * 255).rounded()), b = Int((c.b * 255).rounded())
        let hex = String(format: "%02X%02X%02X", r, g, b)
        func f(_ v: Double) -> String { String(format: "%.3f", v) }
        switch self {
        case .hex: return "#" + hex
        case .hexPlain: return hex
        case .rgb: return "rgb(\(r), \(g), \(b))"
        case .rgba01: return "\(f(c.r)), \(f(c.g)), \(f(c.b)), \(f(c.a))"
        case .hsl:
            let (h, s, l) = ColourMath.hsl(c)
            return "hsl(\(Int(h.rounded())), \(Int((s * 100).rounded()))%, \(Int((l * 100).rounded()))%)"
        case .swiftUI: return "Color(red: \(f(c.r)), green: \(f(c.g)), blue: \(f(c.b)))"
        case .nsColor: return "NSColor(srgbRed: \(f(c.r)), green: \(f(c.g)), blue: \(f(c.b)), alpha: \(f(c.a)))"
        case .css: return "--colour: #\(hex.lowercased());"
        }
    }
}

public enum ColourMath {
    /// Hue in degrees, saturation and lightness 0–1.
    public static func hsl(_ c: RGBA) -> (Double, Double, Double) {
        let mx = max(c.r, c.g, c.b), mn = min(c.r, c.g, c.b)
        let l = (mx + mn) / 2
        guard mx != mn else { return (0, 0, l) }
        let d = mx - mn
        let s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn)
        var h: Double
        if mx == c.r { h = (c.g - c.b) / d + (c.g < c.b ? 6 : 0) } else if mx == c.g { h = (c.b - c.r) / d + 2 } else { h = (c.r - c.g) / d + 4 }
        h *= 60
        return (h, s, l)
    }

    /// WCAG 2 relative luminance.
    public static func luminance(_ c: RGBA) -> Double {
        func ch(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b)
    }

    /// WCAG 2 contrast ratio, 1 to 21.
    public static func contrast(_ a: RGBA, _ b: RGBA) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// What a contrast ratio passes: AAA, AA, AA for large text only, or nothing.
    public static func rating(_ ratio: Double) -> String {
        if ratio >= 7 { return "AAA" }
        if ratio >= 4.5 { return "AA" }
        if ratio >= 3 { return "AA large text only" }
        return "Fails"
    }
}

/// The text inside a QR code for each kind of content.
public enum QRContent: Equatable, Sendable {
    case text(String)
    case wifi(ssid: String, password: String, security: String, hidden: Bool)
    case email(to: String, subject: String, body: String)
    case phone(String)
    case sms(number: String, message: String)

    public var payload: String {
        switch self {
        case .text(let s): return s
        case let .wifi(ssid, password, security, hidden):
            func esc(_ s: String) -> String {
                var o = ""
                for ch in s { if "\\;,\":".contains(ch) { o.append("\\") }; o.append(ch) }
                return o
            }
            let t = security == "nopass" || password.isEmpty ? "nopass" : security
            return "WIFI:T:\(t);S:\(esc(ssid));" + (t == "nopass" ? "" : "P:\(esc(password));") + (hidden ? "H:true;" : "") + ";"
        case let .email(to, subject, body):
            var q: [String] = []
            let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=?+"))
            if !subject.isEmpty { q.append("subject=" + (subject.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")) }
            if !body.isEmpty { q.append("body=" + (body.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")) }
            return "mailto:\(to)" + (q.isEmpty ? "" : "?" + q.joined(separator: "&"))
        case .phone(let n): return "tel:" + n.filter { $0.isNumber || $0 == "+" }
        case let .sms(n, m): return "SMSTO:" + n.filter { $0.isNumber || $0 == "+" } + ":" + m
        }
    }
}

/// Placing pictures side by side or one under another.
public enum Combine {
    public enum Direction: String, Codable, CaseIterable, Sendable { case horizontal, vertical }
    public enum Align: String, Codable, CaseIterable, Sendable { case start, centre, end }

    /// Where each picture goes (top-left origin) and the size of the whole.
    public static func layout(_ sizes: [CGSize], direction: Direction, align: Align, spacing: CGFloat) -> (CGSize, [CGRect]) {
        guard !sizes.isEmpty else { return (.zero, []) }
        let across = direction == .horizontal ? sizes.map(\.height).max()! : sizes.map(\.width).max()!
        var pos: CGFloat = 0
        var rects: [CGRect] = []
        for s in sizes {
            let length = direction == .horizontal ? s.width : s.height
            let thick = direction == .horizontal ? s.height : s.width
            let off: CGFloat = align == .start ? 0 : align == .centre ? ((across - thick) / 2).rounded() : across - thick
            rects.append(direction == .horizontal ? CGRect(x: pos, y: off, width: s.width, height: s.height)
                                                  : CGRect(x: off, y: pos, width: s.width, height: s.height))
            pos += length + spacing
        }
        pos -= spacing
        return (direction == .horizontal ? CGSize(width: pos, height: across) : CGSize(width: across, height: pos), rects)
    }

    /// Tiles of a picture in rows × columns, top-left origin, covering every pixel (the last row and column take the rest).
    public static func split(_ size: CGSize, rows: Int, columns: Int) -> [CGRect] {
        let rows = max(1, rows), cols = max(1, columns)
        let w = (size.width / CGFloat(cols)).rounded(.down), h = (size.height / CGFloat(rows)).rounded(.down)
        var out: [CGRect] = []
        for r in 0..<rows {
            for c in 0..<cols {
                let x = CGFloat(c) * w, y = CGFloat(r) * h
                out.append(CGRect(x: x, y: y, width: c == cols - 1 ? size.width - x : w, height: r == rows - 1 ? size.height - y : h))
            }
        }
        return out
    }

    /// A new size that fits within `maxSide` (keeping the shape), or the size scaled by `percent`.
    public static func resized(_ size: CGSize, maxSide: CGFloat? = nil, percent: CGFloat? = nil) -> CGSize {
        var f: CGFloat = 1
        if let maxSide, maxSide > 0 { f = min(1, maxSide / max(size.width, size.height)) }
        if let percent, percent > 0 { f = percent / 100 }
        return CGSize(width: max(1, (size.width * f).rounded()), height: max(1, (size.height * f).rounded()))
    }
}

/// Measuring on screen: how far the same colour continues from a point in each direction.
public enum EdgeFinder {
    /// Steps from (x, y) until `differs` says the pixel is a new colour, or the edge of the picture.
    /// Returns the number of pixels that still belong (0 if the neighbour already differs).
    public static func run(from x: Int, _ y: Int, dx: Int, dy: Int, width: Int, height: Int, differs: (Int, Int) -> Bool) -> Int {
        var n = 0, cx = x, cy = y
        while true {
            let nx = cx + dx, ny = cy + dy
            guard nx >= 0, ny >= 0, nx < width, ny < height, !differs(nx, ny) else { return n }
            n += 1; cx = nx; cy = ny
        }
    }
}

extension EditorDocument {
    /// The marks and crop turned a quarter to the right (or left), for rotating the picture with them.
    public func rotated(clockwise: Bool) -> EditorDocument {
        var d = self
        let W = size.width, H = size.height
        func t(_ p: CGPoint) -> CGPoint { clockwise ? CGPoint(x: H - p.y, y: p.x) : CGPoint(x: p.y, y: W - p.x) }
        d.size = CGSize(width: H, height: W)
        d.annotations = annotations.map { a in
            var a = a
            if a.kind == .text || a.kind == .counter {
                // Words and numbers stay upright: move them, keep their size.
                let b = a.box, c = t(CGPoint(x: b.midX, y: b.midY))
                a.points = [CGPoint(x: c.x - b.width / 2, y: c.y - b.height / 2), CGPoint(x: c.x + b.width / 2, y: c.y + b.height / 2)]
            } else {
                a.points = a.points.map(t)
            }
            return a
        }
        d.crop = crop.map { r in
            let a = t(r.origin), b = t(CGPoint(x: r.maxX, y: r.maxY))
            return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        }
        d.orientation = (orientation + (clockwise ? 1 : 3)) % 4 + (orientation >= 4 ? 4 : 0)
        return d
    }

    /// The marks and crop mirrored left to right (or top to bottom).
    public func flipped(horizontally: Bool) -> EditorDocument {
        var d = self
        func t(_ p: CGPoint) -> CGPoint { horizontally ? CGPoint(x: size.width - p.x, y: p.y) : CGPoint(x: p.x, y: size.height - p.y) }
        d.annotations = annotations.map { a in
            var a = a
            if a.kind == .text || a.kind == .counter {
                let b = a.box, c = t(CGPoint(x: b.midX, y: b.midY))
                a.points = [CGPoint(x: c.x - b.width / 2, y: c.y - b.height / 2), CGPoint(x: c.x + b.width / 2, y: c.y + b.height / 2)]
            } else {
                a.points = a.points.map(t)
            }
            return a
        }
        d.crop = crop.map { r in
            horizontally ? CGRect(x: size.width - r.maxX, y: r.minY, width: r.width, height: r.height)
                         : CGRect(x: r.minX, y: size.height - r.maxY, width: r.width, height: r.height)
        }
        // Mirroring after t quarter turns is the same as mirroring first and turning −t (a vertical flip is a
        // horizontal one plus a half turn).
        let mirrored = orientation >= 4
        let t = orientation % 4
        let turns = horizontally ? (4 - t) % 4 : (6 - t) % 4
        d.orientation = turns + (mirrored ? 0 : 4)
        return d
    }
}
