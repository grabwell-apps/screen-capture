import CoreGraphics
import Foundation

/// Conversions between the area the user chose on an overlay (points, bottom-left origin, as AppKit draws) and
/// what capture needs: a pixel crop of the frozen screen image, or a top-left source rectangle for recording.
public enum Geometry {
    /// The pixel rectangle of `rect` (overlay points, bottom-left origin, in a view of `viewSize`) inside an image
    /// of `imageSize` pixels. Rounded outwards to whole pixels and kept inside the image.
    public static func pixelCrop(_ rect: CGRect, viewSize: CGSize, imageSize: CGSize) -> CGRect {
        guard viewSize.width > 0, viewSize.height > 0 else { return .zero }
        let sx = imageSize.width / viewSize.width, sy = imageSize.height / viewSize.height
        let flipped = CGRect(x: rect.minX * sx, y: (viewSize.height - rect.maxY) * sy, width: rect.width * sx, height: rect.height * sy)
        return flipped.integral.intersection(CGRect(origin: .zero, size: imageSize))
    }

    /// The same area with a top-left origin, in points (what a recording's source rectangle uses).
    public static func topLeft(_ rect: CGRect, viewHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: viewHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// A rectangle from two corners, kept inside `bounds`.
    public static func rect(from a: CGPoint, to b: CGPoint, in bounds: CGRect) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)).intersection(bounds)
    }

    /// Converts a window frame from global top-left coordinates (CoreGraphics window list) to AppKit's global
    /// bottom-left coordinates, given the height of the main (menu bar) screen.
    public static func appKitFrame(fromCG r: CGRect, mainScreenHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: mainScreenHeight - r.maxY, width: r.width, height: r.height)
    }
}
