import Foundation

/// How a recording (or a shrunk video) is encoded. The Mac's hardware encoder works to a quality target rather
/// than a fixed bit rate, so still screens cost almost nothing and only movement uses bits.
public struct Encoding: Equatable, Sendable {
    public var codec: VideoCodec
    /// Encoder quality, 0…1. Below about 0.6, small text smears.
    public var quality: Double
    public var fps: Int
    /// Record every pixel of a Retina screen (sharp, larger) instead of the screen's point size.
    public var retina: Bool

    public init(codec: VideoCodec, quality: Double, fps: Int, retina: Bool) {
        self.codec = codec; self.quality = min(max(quality, 0.3), 1); self.fps = min(max(fps, 5), 60); self.retina = retina
    }

    /// Output size for a source of `points` × `scale`: point size, or full pixels when `retina` is on. Always even
    /// (the encoders need it) and at least 2.
    public func outputSize(points: CGSize, scale: Double) -> (width: Int, height: Int) {
        let f = retina ? max(scale, 1) : 1
        func even(_ v: Double) -> Int { max(2, Int((v * f).rounded()) / 2 * 2) }
        return (even(points.width), even(points.height))
    }

    /// Rough megabytes per minute for typical screen work (documents, code, browsing), from trial encodes of a
    /// real 28-minute Retina recording (20 Dec 2026): point size q0.65 30 fps ≈ 7 MB/min, Retina ≈ 18 MB/min.
    /// Only a guide: video and constant movement cost much more, still screens much less.
    public func estimatedMBPerMinute(pixels: Double = 1512 * 982) -> Double {
        let measured = 7.1 * pixels / (1512 * 982)
        let qualityFactor = pow(2.0, (quality - 0.65) / 0.14)      // measured: q0.50 gave 0.47× of q0.65
        let fpsFactor = 0.4 + 0.6 * Double(fps) / 30
        let codecFactor = codec == .h264 ? 1.3 : 1
        return measured * qualityFactor * fpsFactor * codecFactor * (retina ? 2.5 : 1)
    }
}

public enum RecordingPreset: String, Codable, CaseIterable, Sendable {
    case smallest, standard, sharp, custom

    public var title: String {
        switch self {
        case .smallest: return "Smallest"
        case .standard: return "Standard"
        case .sharp: return "Sharp (Retina)"
        case .custom: return "Custom"
        }
    }

    public var detail: String {
        switch self {
        case .smallest: return "Point size, 24 frames a second. For long recordings and sharing."
        case .standard: return "Point size, 30 frames a second. Text stays readable; about a tenth of macOS's size."
        case .sharp: return "Every Retina pixel, 30 frames a second. As crisp as the screen, still far smaller."
        case .custom: return "Your own codec, quality, frame rate and size."
        }
    }

    public var encoding: Encoding? {
        switch self {
        case .smallest: return Encoding(codec: .hevc, quality: 0.60, fps: 24, retina: false)
        case .standard: return Encoding(codec: .hevc, quality: 0.65, fps: 30, retina: false)
        case .sharp: return Encoding(codec: .hevc, quality: 0.65, fps: 30, retina: true)
        case .custom: return nil
        }
    }
}

/// Byte counts the way Finder shows them (decimal units).
public func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

/// 0:07, 12:34, 1:02:03.
public func formatDuration(_ seconds: Double) -> String {
    let s = max(0, Int(seconds.rounded(.down)))
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}
