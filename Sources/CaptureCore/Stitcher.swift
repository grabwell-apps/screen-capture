import Foundation

/// Joins the frames of a scrolling capture into one tall picture. Each frame is described by one signature per
/// pixel row (any stable summary of the row, e.g. a hash of its pixels). A new frame is placed where its top rows
/// match the bottom rows of the picture so far; only rows below that are added. Rows that never change at the top
/// and bottom of every frame (a sticky header or footer) are kept once, not repeated.
public struct Stitcher {
    public private(set) var rows: [UInt64] = []
    /// For each output row: (frame index, row within that frame).
    public private(set) var sources: [(frame: Int, row: Int)] = []
    private var frames = 0
    private var header = 0, footer = 0
    private var bandsDetected = false
    private var lastFrame: [UInt64] = []

    /// Frames shorter than this many matching rows are treated as "didn't move".
    public var minimumOverlap = 24

    public init() {}

    public enum Result: Equatable { case first, added(Int), unchanged, noMatch }

    /// Adds a frame. Returns how many new rows it contributed.
    @discardableResult
    public mutating func add(_ frame: [UInt64]) -> Result {
        defer { frames += 1 }
        guard !frame.isEmpty else { return .unchanged }
        if rows.isEmpty {
            rows = frame
            sources = frame.indices.map { (frames, $0) }
            lastFrame = frame
            return .first
        }
        if frame == lastFrame { return .unchanged }
        if !bandsDetected { detectFixedBands(lastFrame, frame); bandsDetected = true }
        let body = Array(frame[header..<(frame.count - footer)])
        let previousBody = Array(lastFrame[header..<(lastFrame.count - footer)])
        guard let shift = Stitcher.bestShift(previous: previousBody, next: body, minimumOverlap: minimumOverlap) else {
            return .noMatch
        }
        lastFrame = frame
        guard shift > 0 else { return .unchanged }
        // The output so far ends with the previous frame's footer; insert new body rows before it.
        let newRows = Array(body.suffix(shift))
        let insertAt = rows.count - footer
        rows.insert(contentsOf: newRows, at: insertAt)
        let firstNew = header + body.count - shift
        sources.insert(contentsOf: (0..<shift).map { (frames, firstNew + $0) }, at: insertAt)
        if footer > 0 {   // the footer rows now come from the newest frame
            for k in 0..<footer { sources[sources.count - footer + k] = (frames, frame.count - footer + k) }
        }
        return .added(shift)
    }

    /// The scroll distance (in rows) that best lines `next` up under `previous`: the largest overlap where next's top
    /// rows equal previous's bottom rows. Nil when no overlap of at least `minimumOverlap` rows exists.
    public static func bestShift(previous: [UInt64], next: [UInt64], minimumOverlap: Int) -> Int? {
        let n = min(previous.count, next.count)
        guard n > 0 else { return nil }
        // Try small scroll distances first (largest overlap).
        for shift in 0...max(0, n - min(minimumOverlap, n)) {
            let overlap = n - shift
            if overlap < min(minimumOverlap, n) { break }
            var ok = true
            var distinct = Set<UInt64>()
            for i in 0..<overlap where ok {
                if previous[previous.count - overlap + i] != next[i] { ok = false }
                if distinct.count < 3 { distinct.insert(next[i]) }
            }
            // A plain area (all rows alike) matches at any shift: don't trust it unless nothing moved.
            if ok && (distinct.count >= 3 || shift == 0) { return shift }
        }
        return nil
    }

    /// Rows identical at the very top and bottom of the first two frames are a fixed header/footer.
    private mutating func detectFixedBands(_ a: [UInt64], _ b: [UInt64]) {
        let n = min(a.count, b.count)
        var top = 0
        while top < n / 3 && a[top] == b[top] { top += 1 }
        var bottom = 0
        while bottom < n / 3 && a[a.count - 1 - bottom] == b[b.count - 1 - bottom] { bottom += 1 }
        // If the frames are identical in the middle too, nothing moved yet: no bands.
        if top + bottom >= n - minimumOverlap { return }
        header = top
        footer = bottom
    }
}
