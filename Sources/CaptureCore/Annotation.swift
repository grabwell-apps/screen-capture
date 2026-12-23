import CoreGraphics
import Foundation

/// The editor's tools. Each has a single key (shown in its tooltip).
public enum EditorTool: String, Codable, CaseIterable, Sendable {
    case select, rectangle, ellipse, line, arrow, pen, highlighter, text, counter, blur, pixelate, redact, spotlight, magnifier, crop

    public var key: Character {
        switch self {
        case .select: return "v"
        case .rectangle: return "r"
        case .ellipse: return "o"
        case .line: return "l"
        case .arrow: return "a"
        case .pen: return "p"
        case .highlighter: return "h"
        case .text: return "t"
        case .counter: return "n"
        case .blur: return "b"
        case .pixelate: return "x"
        case .redact: return "d"
        case .spotlight: return "s"
        case .magnifier: return "m"
        case .crop: return "c"
        }
    }

    public var title: String {
        switch self {
        case .select: return "Select and Move"
        case .rectangle: return "Rectangle"
        case .ellipse: return "Oval"
        case .line: return "Line"
        case .arrow: return "Arrow"
        case .pen: return "Pen"
        case .highlighter: return "Highlighter"
        case .text: return "Text"
        case .counter: return "Step Number"
        case .blur: return "Blur"
        case .pixelate: return "Pixelate"
        case .redact: return "Redact (solid)"
        case .spotlight: return "Spotlight"
        case .magnifier: return "Magnifier"
        case .crop: return "Crop"
        }
    }

    /// The kind of mark this tool draws (select and crop draw none).
    public var kind: AnnotationKind? { AnnotationKind(rawValue: rawValue) }
}

public enum AnnotationKind: String, Codable, CaseIterable, Sendable {
    case rectangle, ellipse, line, arrow, pen, highlighter, text, counter, blur, pixelate, redact, spotlight, magnifier

    /// Drawn by dragging out a box (two corners).
    public var isBox: Bool { [.rectangle, .ellipse, .blur, .pixelate, .redact, .spotlight, .magnifier].contains(self) }
    /// Hides what's under it.
    public var hides: Bool { self == .blur || self == .pixelate || self == .redact }
    /// Drawn by dragging from one end to the other.
    public var isSegment: Bool { self == .line || self == .arrow }
    /// Drawn as a free path.
    public var isPath: Bool { self == .pen || self == .highlighter }
    /// Placed with one click.
    public var isPlaced: Bool { self == .text || self == .counter }
    /// Uses the picture underneath (and so stays below ordinary marks when the picture is flattened).
    public var readsPicture: Bool { [.blur, .pixelate, .magnifier].contains(self) }
}

public struct RGBA: Codable, Equatable, Hashable, Sendable {
    public var r, g, b, a: Double
    public init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }
    public var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
    /// Black or white, whichever reads better on this colour.
    public var contrasting: RGBA { (0.299 * r + 0.587 * g + 0.114 * b) > 0.6 ? RGBA(0, 0, 0) : RGBA(1, 1, 1) }

    public static let red = RGBA(0.93, 0.2, 0.2), orange = RGBA(1, 0.58, 0), yellow = RGBA(1, 0.84, 0.04)
    public static let green = RGBA(0.2, 0.73, 0.3), blue = RGBA(0.1, 0.47, 1), purple = RGBA(0.6, 0.3, 0.9)
    public static let black = RGBA(0, 0, 0), white = RGBA(1, 1, 1)
    public static let palette: [RGBA] = [.red, .orange, .yellow, .green, .blue, .purple, .black, .white]
}

/// How step numbers count.
public enum CounterStyle: String, Codable, CaseIterable, Sendable {
    case numbers, upperLetters, lowerLetters, upperRoman, lowerRoman

    public var title: String {
        switch self {
        case .numbers: return "1 2 3"
        case .upperLetters: return "A B C"
        case .lowerLetters: return "a b c"
        case .upperRoman: return "I II III"
        case .lowerRoman: return "i ii iii"
        }
    }

    public func label(_ n: Int) -> String {
        switch self {
        case .numbers: return String(n)
        case .upperLetters: return CounterStyle.letters(n)
        case .lowerLetters: return CounterStyle.letters(n).lowercased()
        case .upperRoman: return CounterStyle.roman(n)
        case .lowerRoman: return CounterStyle.roman(n).lowercased()
        }
    }

    /// 1 → A, 26 → Z, 27 → AA (like spreadsheet columns); 0 or less → the number itself.
    static func letters(_ n: Int) -> String {
        guard n > 0 else { return String(n) }
        var n = n, s = ""
        while n > 0 {
            n -= 1
            s = String(UnicodeScalar(UInt8(65 + n % 26))) + s
            n /= 26
        }
        return s
    }

    static func roman(_ n: Int) -> String {
        guard n > 0, n < 4000 else { return String(n) }
        let table: [(Int, String)] = [(1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"), (90, "XC"),
                                      (50, "L"), (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")]
        var n = n, s = ""
        for (v, r) in table { while n >= v { s += r; n -= v } }
        return s
    }
}

/// One mark on the picture. Coordinates are in the picture's points, top-left origin.
public struct Annotation: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var kind: AnnotationKind
    /// Box and segment kinds: two points. Paths: every point. Text and counters: the top-left corner and the bottom-right
    /// corner of what was drawn (kept up to date by the editor, for selecting).
    public var points: [CGPoint]
    public var color = RGBA.red
    public var width = 4.0
    public var filled = false
    public var fontSize = 24.0
    public var text = ""
    public var textBackground = false
    public var number = 1
    public var counterStyle = CounterStyle.numbers
    /// Blur radius, pixel size, spotlight darkness (0–1) or magnifier zoom, by kind.
    public var strength = 0.0
    /// Blur and pixelate: the least strength that keeps the text under the box unreadable (found by reading it).
    public var floor: Double?

    /// The strength actually used: never below the floor.
    public var effectiveStrength: Double { max(strength, floor ?? 0) }

    public init(kind: AnnotationKind, points: [CGPoint]) {
        self.kind = kind
        self.points = points
        strength = Annotation.defaultStrength(kind)
        if kind == .highlighter { color = .yellow; width = 18 }
        if kind == .redact { color = .black }
    }

    public static func defaultStrength(_ kind: AnnotationKind) -> Double {
        switch kind {
        case .blur: return 12
        case .pixelate: return 12
        case .spotlight: return 0.55
        case .magnifier: return 2
        default: return 0
        }
    }

    /// The box between the first two points (any drag direction).
    public var box: CGRect {
        guard let a = points.first else { return .null }
        let b = points.count > 1 ? points[1] : a
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// Everything the mark covers, including its line width.
    public var bounds: CGRect {
        guard !points.isEmpty else { return .null }
        let pad = kind.isPlaced ? 0 : width / 2 + (kind == .arrow ? width * 2 + 6 : 0)
        if kind.isPath {
            let xs = points.map(\.x), ys = points.map(\.y)
            return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!).insetBy(dx: -pad, dy: -pad)
        }
        return box.insetBy(dx: -pad, dy: -pad)
    }

    /// Whether a click at `p` picks this mark.
    public func contains(_ p: CGPoint, tolerance: Double = 6) -> Bool {
        let reach = tolerance + width / 2
        switch kind {
        case .line, .arrow:
            return points.count > 1 && Annotation.distance(p, points[0], points[1]) <= reach
        case .pen, .highlighter:
            if points.count == 1 { return hypot(p.x - points[0].x, p.y - points[0].y) <= reach }
            return zip(points, points.dropFirst()).contains { Annotation.distance(p, $0, $1) <= reach }
        case .ellipse where !filled:
            // Near the outline, or anywhere inside a small oval.
            let r = box
            guard r.width > 0, r.height > 0 else { return false }
            let nx = (p.x - r.midX) / (r.width / 2), ny = (p.y - r.midY) / (r.height / 2)
            let d = sqrt(nx * nx + ny * ny)
            let edge = reach / max(1, min(r.width, r.height) / 2)
            return abs(d - 1) <= edge || (d < 1 && min(r.width, r.height) < 60)
        default:
            return box.insetBy(dx: -reach, dy: -reach).contains(p)
        }
    }

    public func moved(by d: CGVector) -> Annotation {
        var a = self
        a.points = points.map { CGPoint(x: $0.x + d.dx, y: $0.y + d.dy) }
        return a
    }

    /// Handles for changing a selected mark: the two ends of a segment, or the corners and edge middles of a box.
    public var handles: [CGPoint] {
        if kind.isSegment, points.count > 1 { return [points[0], points[1]] }
        guard kind.isBox else { return [] }
        let r = box
        return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                CGPoint(x: r.maxX, y: r.midY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.midX, y: r.maxY),
                CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX, y: r.midY)]
    }

    /// The mark with handle `index` dragged to `p`.
    public func dragging(handle index: Int, to p: CGPoint) -> Annotation {
        var a = self
        if kind.isSegment, points.count > 1, index < 2 {
            a.points[index] = p
            return a
        }
        guard kind.isBox else { return a }
        var r = box
        var minX = r.minX, minY = r.minY, maxX = r.maxX, maxY = r.maxY
        switch index {
        case 0: minX = p.x; minY = p.y
        case 1: minY = p.y
        case 2: maxX = p.x; minY = p.y
        case 3: maxX = p.x
        case 4: maxX = p.x; maxY = p.y
        case 5: maxY = p.y
        case 6: minX = p.x; maxY = p.y
        case 7: minX = p.x
        default: break
        }
        r = CGRect(x: min(minX, maxX), y: min(minY, maxY), width: abs(maxX - minX), height: abs(maxY - minY))
        a.points = [r.origin, CGPoint(x: r.maxX, y: r.maxY)]
        return a
    }

    /// Shift while drawing: a square box, or a line at a multiple of 45°.
    public static func constrained(from a: CGPoint, to b: CGPoint, kind: AnnotationKind) -> CGPoint {
        let dx = b.x - a.x, dy = b.y - a.y
        if kind.isBox {
            let s = max(abs(dx), abs(dy))
            return CGPoint(x: a.x + (dx < 0 ? -s : s), y: a.y + (dy < 0 ? -s : s))
        }
        guard kind.isSegment else { return b }
        let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
        let len = hypot(dx, dy)
        return CGPoint(x: a.x + cos(angle) * len, y: a.y + sin(angle) * len)
    }

    /// The three corners of an arrowhead pointing at `to`.
    public static func arrowHead(from: CGPoint, to: CGPoint, width: Double) -> [CGPoint] {
        let len = max(12, width * 3.5), half = max(6, width * 1.8)
        let angle = atan2(to.y - from.y, to.x - from.x)
        let total = hypot(to.x - from.x, to.y - from.y)
        let l = min(len, total * 0.6)
        let base = CGPoint(x: to.x - cos(angle) * l, y: to.y - sin(angle) * l)
        let h = min(half, l * 0.6)
        return [to, CGPoint(x: base.x + sin(angle) * h, y: base.y - cos(angle) * h),
                CGPoint(x: base.x - sin(angle) * h, y: base.y + cos(angle) * h)]
    }

    /// Distance from `p` to the segment `a`–`b`.
    public static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    /// Too small to keep (a click that was meant to select, or a slip).
    public var isTiny: Bool {
        if kind.isPlaced { return false }
        if kind.isPath { return points.count < 2 && kind == .highlighter }
        let r = box
        return kind.isSegment ? hypot(r.width, r.height) < 4 : (r.width < 4 || r.height < 4)
    }
}

/// Everything about an edited picture except its pixels: the marks and the crop.
public struct EditorDocument: Codable, Equatable, Sendable {
    /// The picture's size in points (pixels ÷ scale).
    public var size: CGSize
    public var scale: Double
    public var annotations: [Annotation] = []
    /// In points; nil = the whole picture.
    public var crop: CGRect?
    /// The background behind the picture (Beautify); nil or disabled = none.
    public var backdrop: Backdrop?
    private var turns: Int?
    /// How the original picture is shown: 0–3 quarter turns to the right, plus 4 when it is mirrored first.
    public var orientation: Int {
        get { turns ?? 0 }
        set { turns = newValue == 0 ? nil : newValue }
    }

    /// Whether the document still holds the pixels under blur, pixelate or redact marks.
    public var hasRedactions: Bool { annotations.contains { $0.kind.hides } }

    public init(size: CGSize, scale: Double) { self.size = size; self.scale = scale }

    /// The next step number: one more than the highest so far (1 on an empty picture).
    public var nextCounter: Int { (annotations.filter { $0.kind == .counter }.map(\.number).max() ?? 0) + 1 }

    /// The topmost mark at a point.
    public func hit(_ p: CGPoint, tolerance: Double = 6) -> Annotation? {
        annotations.last { $0.contains(p, tolerance: tolerance) }
    }

    /// The area that is exported, in points.
    public var outputRect: CGRect {
        let all = CGRect(origin: .zero, size: size)
        return (crop?.intersection(all)).flatMap { $0.isEmpty ? nil : $0 } ?? all
    }
}

/// Undo and redo for any value: each change records the state before it.
public struct EditStack<State: Equatable> {
    public private(set) var undoStates: [State] = []
    public private(set) var redoStates: [State] = []
    public let limit: Int

    public init(limit: Int = 50) { self.limit = limit }

    public mutating func record(_ before: State) {
        if undoStates.last == before { return }
        undoStates.append(before)
        if undoStates.count > limit { undoStates.removeFirst(undoStates.count - limit) }
        redoStates.removeAll()
    }

    public mutating func undo(_ current: State) -> State? {
        guard let s = undoStates.popLast() else { return nil }
        redoStates.append(current)
        return s
    }

    public mutating func redo(_ current: State) -> State? {
        guard let s = redoStates.popLast() else { return nil }
        undoStates.append(current)
        return s
    }

    public var canUndo: Bool { !undoStates.isEmpty }
    public var canRedo: Bool { !redoStates.isEmpty }
}

/// An editable copy: the original picture plus every mark, so it can be opened and changed later.
public struct EditorProject: Codable {
    public static let fileExtension = "gwcapture"
    public var format = 1
    public var document: EditorDocument
    /// The original picture, PNG.
    public var picture: Data

    public init(document: EditorDocument, picture: Data) { self.document = document; self.picture = picture }

    public func encoded() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return try e.encode(self)
    }

    public static func decode(_ data: Data) throws -> EditorProject {
        let p = try JSONDecoder().decode(EditorProject.self, from: data)
        guard p.format <= 1 else { throw CocoaError(.fileReadCorruptFile) }
        return p
    }
}
