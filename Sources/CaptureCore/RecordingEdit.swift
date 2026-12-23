import Foundation

/// What happened on screen while recording, kept beside the recording so the editor can zoom to clicks and follow the
/// pointer afterwards. Positions are fractions of the recorded area (0–1, top-left origin); times are seconds into the
/// recording (pauses left out, like the file).
public struct RecordingTrack: Codable, Equatable, Sendable {
    public struct Point: Codable, Equatable, Sendable {
        public var t: Double, x: Double, y: Double
        public init(t: Double, x: Double, y: Double) { self.t = t; self.x = x; self.y = y }
    }
    public struct Click: Codable, Equatable, Sendable {
        public var t: Double, x: Double, y: Double, right: Bool
        public init(t: Double, x: Double, y: Double, right: Bool = false) { self.t = t; self.x = x; self.y = y; self.right = right }
    }
    /// The recorded area's size in points.
    public var width: Double, height: Double
    public var pointer: [Point] = []
    public var clicks: [Click] = []
    /// Times keys were pressed (only known with the Accessibility permission).
    public var typing: [Double] = []

    public init(width: Double, height: Double) { self.width = width; self.height = height }

    /// A global point (top-left origin) as a fraction of `area`; nil when it's outside by more than a little.
    public static func fraction(_ x: Double, _ y: Double, in area: (x: Double, y: Double, w: Double, h: Double)) -> (Double, Double)? {
        guard area.w > 0, area.h > 0 else { return nil }
        let fx = (x - area.x) / area.w, fy = (y - area.y) / area.h
        guard fx > -0.05, fx < 1.05, fy > -0.05, fy < 1.05 else { return nil }
        return (min(1, max(0, fx)), min(1, max(0, fy)))
    }

    /// The pointer at `t`, averaged over the moment just before so a zoom that follows it glides instead of shaking.
    public func smoothedPointer(at t: Double, window: Double = 0.45) -> (Double, Double)? {
        guard !pointer.isEmpty else { return nil }
        let lo = lowerIndex(t - window), hi = lowerIndex(t + 0.001)
        if hi <= lo { // nothing in the window: the last known place (or the first, before anything moved)
            let p = pointer[max(0, min(pointer.count - 1, hi - 1))]
            return (p.x, p.y)
        }
        var sx = 0.0, sy = 0.0, sw = 0.0
        for i in lo..<hi {
            // Later samples count more.
            let w = 1 + (pointer[i].t - (t - window)) / window
            sx += pointer[i].x * w; sy += pointer[i].y * w; sw += w
        }
        return (sx / sw, sy / sw)
    }

    private func lowerIndex(_ t: Double) -> Int {
        var lo = 0, hi = pointer.count
        while lo < hi { let m = (lo + hi) / 2; if pointer[m].t < t { lo = m + 1 } else { hi = m } }
        return lo
    }
}

/// A stretch of the recording, in seconds of the original.
public struct TimeSpan: Codable, Equatable, Hashable, Sendable {
    public var start: Double, end: Double
    public init(_ start: Double, _ end: Double) { self.start = min(start, end); self.end = max(start, end) }
    public var length: Double { end - start }
    public func contains(_ t: Double) -> Bool { t >= start && t < end }
    public func overlaps(_ o: TimeSpan) -> Bool { start < o.end && o.start < end }
}

public struct ZoomSegment: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var span: TimeSpan
    /// 1.25× to 4×.
    public var level: Double
    /// Follow the pointer, or stay on `x`, `y` (fractions of the picture).
    public var follow: Bool
    public var x: Double, y: Double
    /// Made by the automatic zoom (replaced when it runs again); false once the user changes it.
    public var automatic: Bool
    public init(span: TimeSpan, level: Double = 2, follow: Bool = true, x: Double = 0.5, y: Double = 0.5, automatic: Bool = false) {
        self.span = span; self.level = level; self.follow = follow; self.x = x; self.y = y; self.automatic = automatic
    }
}

public struct SpeedSegment: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var span: TimeSpan
    public var factor: Double
    public init(span: TimeSpan, factor: Double) { self.span = span; self.factor = factor }
}

/// Every change made to a recording in the editor. The recording itself is never changed; exporting writes a new file.
public struct RecordingEdit: Codable, Equatable, Sendable {
    public var duration: Double
    public var trimStart = 0.0
    public var trimEnd: Double
    public var cuts: [TimeSpan] = []
    public var speeds: [SpeedSegment] = []
    public var zooms: [ZoomSegment] = []
    public var autoZoom = true
    public var autoZoomLevel = 2.0
    public var backdrop = Backdrop()
    /// Part of the picture kept, as fractions (x, y, width, height; top-left origin); nil = all of it.
    public var crop: [Double]?
    public var volume = 1.0
    public var muted = false

    public init(duration: Double) {
        self.duration = duration
        trimEnd = duration
    }

    public static let speedChoices: [Double] = [0.5, 0.75, 1.25, 1.5, 2, 3, 4, 8]
    public static let easing = 0.6

    /// One kept stretch of the original and how fast it plays.
    public struct Piece: Equatable, Sendable {
        public var span: TimeSpan
        public var speed: Double
        public var outputLength: Double { span.length / speed }
    }

    /// The stretches that make the finished video, in order: inside the trim, minus the cuts, split where the speed changes.
    public var pieces: [Piece] {
        var kept = [TimeSpan(max(0, trimStart), min(duration, trimEnd))]
        for c in cuts.sorted(by: { $0.start < $1.start }) {
            kept = kept.flatMap { k -> [TimeSpan] in
                guard k.overlaps(c) else { return [k] }
                var out: [TimeSpan] = []
                if c.start > k.start { out.append(TimeSpan(k.start, c.start)) }
                if c.end < k.end { out.append(TimeSpan(c.end, k.end)) }
                return out
            }
        }
        var out: [Piece] = []
        for k in kept where k.length > 0.001 {
            // Split at every speed boundary inside this stretch.
            var marks = Set([k.start, k.end])
            for s in speeds { for b in [s.span.start, s.span.end] where b > k.start && b < k.end { marks.insert(b) } }
            let sorted = marks.sorted()
            for i in 0..<(sorted.count - 1) {
                let span = TimeSpan(sorted[i], sorted[i + 1])
                guard span.length > 0.001 else { continue }
                let mid = (span.start + span.end) / 2
                let speed = speeds.last(where: { $0.span.contains(mid) })?.factor ?? 1
                out.append(Piece(span: span, speed: speed))
            }
        }
        return out
    }

    public var outputDuration: Double { pieces.reduce(0) { $0 + $1.outputLength } }

    /// The moment of the original shown at `output` seconds into the finished video.
    public func sourceTime(output: Double) -> Double {
        var left = max(0, output)
        let ps = pieces
        for p in ps {
            if left <= p.outputLength { return p.span.start + left * p.speed }
            left -= p.outputLength
        }
        return ps.last?.span.end ?? trimEnd
    }

    /// Where moment `source` of the original lands in the finished video; nil when it was cut away.
    public func outputTime(source: Double) -> Double? {
        var acc = 0.0
        for p in pieces {
            if source >= p.span.start && source <= p.span.end { return acc + (source - p.span.start) / p.speed }
            acc += p.outputLength
        }
        return nil
    }

    /// Which zoom is in use at `t` (original seconds), how far in (1 = no zoom), and the centre (fractions).
    public func zoom(at t: Double, track: RecordingTrack?) -> (scale: Double, x: Double, y: Double) {
        var best: (scale: Double, x: Double, y: Double) = (1, 0.5, 0.5)
        for z in zooms {
            let e = min(RecordingEdit.easing, z.span.length / 2)
            guard t >= z.span.start - 0.0001, t <= z.span.end + 0.0001, e > 0 else { continue }
            let into = min(1, (t - z.span.start) / e), outOf = min(1, (z.span.end - t) / e)
            let k = RecordingEdit.smooth(max(0, min(into, outOf)))
            let scale = 1 + (z.level - 1) * k
            guard scale >= best.scale else { continue }
            var cx = z.x, cy = z.y
            if z.follow, let p = track?.smoothedPointer(at: t) { cx = p.0; cy = p.1 }
            // Ease the centre from the middle too, so zooming in moves smoothly towards the target.
            cx = 0.5 + (cx - 0.5) * k; cy = 0.5 + (cy - 0.5) * k
            best = (scale, cx, cy)
        }
        let r = RecordingEdit.visible(scale: best.scale, x: best.x, y: best.y)
        return (best.scale, r.x + r.w / 2, r.y + r.h / 2)
    }

    /// The part of the picture shown at a zoom (fractions), kept inside the picture.
    public static func visible(scale: Double, x: Double, y: Double) -> (x: Double, y: Double, w: Double, h: Double) {
        let s = max(1, scale), w = 1 / s, h = 1 / s
        let ox = min(max(0, x - w / 2), 1 - w), oy = min(max(0, y - h / 2), 1 - h)
        return (ox, oy, w, h)
    }

    static func smooth(_ v: Double) -> Double { v * v * (3 - 2 * v) }

    /// Zooms made from the clicks (and typing) of a recording: each click zooms in a little before it and holds for a
    /// while after; clicks and typing close together share one zoom that follows the pointer. Zooms the user made or
    /// changed are kept and nothing automatic is placed over them.
    public mutating func makeAutomaticZooms(from track: RecordingTrack?) {
        zooms.removeAll { $0.automatic }
        guard autoZoom, let track else { return }
        let lead = 0.5, hold = 2.2, joinGap = 1.6, minimum = 1.4
        var events = track.clicks.filter { !$0.right }.map { ($0.t, $0.x, $0.y) }
        events += track.typing.map { t -> (Double, Double, Double) in
            let p = track.smoothedPointer(at: t) ?? (0.5, 0.5)
            return (t, p.0, p.1)
        }
        events.sort { $0.0 < $1.0 }
        var spans: [(TimeSpan, Double, Double)] = []
        for (t, x, y) in events {
            let s = max(0, t - lead), e = min(duration, t + hold)
            if let last = spans.last, s <= last.0.end + joinGap {
                spans[spans.count - 1].0 = TimeSpan(last.0.start, max(last.0.end, e))
            } else {
                spans.append((TimeSpan(s, e), x, y))
            }
        }
        let manual = zooms
        for (span, x, y) in spans where span.length >= minimum && !manual.contains(where: { $0.span.overlaps(span) }) {
            zooms.append(ZoomSegment(span: span, level: autoZoomLevel, follow: true, x: x, y: y, automatic: true))
        }
        zooms.sort { $0.span.start < $1.span.start }
    }

    /// The finished picture's size in points before any background: the crop of a `size` recording.
    public func croppedSize(_ size: (Double, Double)) -> (Double, Double) {
        guard let c = crop, c.count == 4 else { return size }
        return (max(16, (size.0 * c[2]).rounded()), max(16, (size.1 * c[3]).rounded()))
    }

    /// Adds a cut, merging it with cuts it touches.
    public mutating func cut(_ span: TimeSpan) {
        var merged = span
        cuts.removeAll { c in
            if c.overlaps(merged) || c.end == merged.start || c.start == merged.end {
                merged = TimeSpan(min(c.start, merged.start), max(c.end, merged.end))
                return true
            }
            return false
        }
        cuts.append(merged)
        cuts.sort { $0.start < $1.start }
    }

    /// Sets the speed of a stretch, replacing what was set there before.
    public mutating func setSpeed(_ factor: Double, for span: TimeSpan) {
        var out: [SpeedSegment] = []
        for s in speeds {
            guard s.span.overlaps(span) else { out.append(s); continue }
            if s.span.start < span.start { out.append(SpeedSegment(span: TimeSpan(s.span.start, span.start), factor: s.factor)) }
            if s.span.end > span.end { out.append(SpeedSegment(span: TimeSpan(span.end, s.span.end), factor: s.factor)) }
        }
        if abs(factor - 1) > 0.001 { out.append(SpeedSegment(span: span, factor: factor)) }
        speeds = out.sorted { $0.span.start < $1.span.start }
    }

    /// True when exporting would give the same picture as the recording (nothing to do but copy).
    public var isUnchanged: Bool {
        trimStart <= 0.001 && trimEnd >= duration - 0.001 && cuts.isEmpty && speeds.isEmpty && zooms.isEmpty
            && !backdrop.enabled && crop == nil && volume == 1 && !muted
    }
}

/// The track and the edits of one recording, stored together.
public struct RecordingSidecar: Codable, Equatable, Sendable {
    public var fileName: String
    public var track: RecordingTrack?
    public var edit: RecordingEdit?
    public init(fileName: String, track: RecordingTrack? = nil, edit: RecordingEdit? = nil) {
        self.fileName = fileName; self.track = track; self.edit = edit
    }
}
