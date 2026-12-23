// Draws the app icon (our own design: a viewfinder frame around a lens, on a warm gradient) into an .iconset folder.
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let tile = NSBezierPath(roundedRect: NSRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8), xRadius: s * 0.18, yRadius: s * 0.18)
    NSGradient(colors: [NSColor(red: 0.98, green: 0.45, blue: 0.27, alpha: 1), NSColor(red: 0.85, green: 0.16, blue: 0.45, alpha: 1)])!
        .draw(in: tile, angle: -60)
    // Viewfinder corners.
    NSColor.white.setStroke()
    let inset = s * 0.25, len = s * 0.13, lw = s * 0.045
    for (cx, cy, dx, dy) in [(inset, inset, 1.0, 1.0), (s - inset, inset, -1.0, 1.0), (inset, s - inset, 1.0, -1.0), (s - inset, s - inset, -1.0, -1.0)] {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: cx, y: cy + dy * len)); p.line(to: NSPoint(x: cx, y: cy)); p.line(to: NSPoint(x: cx + dx * len, y: cy))
        p.lineWidth = lw; p.lineCapStyle = .round; p.lineJoinStyle = .round
        p.stroke()
    }
    // Lens: ring and a dot.
    let r = s * 0.13
    let ring = NSBezierPath(ovalIn: NSRect(x: s / 2 - r, y: s / 2 - r, width: r * 2, height: r * 2))
    ring.lineWidth = lw
    ring.stroke()
    NSColor.white.setFill()
    NSBezierPath(ovalIn: NSRect(x: s / 2 - r * 0.4, y: s / 2 - r * 0.4, width: r * 0.8, height: r * 0.8)).fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                   ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! draw(px).write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
