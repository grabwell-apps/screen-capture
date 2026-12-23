import AppKit
import CaptureCore

/// Pick Colour and Measure: full-screen tools over the frozen screen.
///
/// Pick Colour: a loupe follows the pointer. Click copies the colour; ⇧-click picks it and stays open (pick a second
/// colour to see their contrast); drag copies the average colour of an area. Measure: lines run from the pointer to
/// the nearest edges in each direction with their lengths; drag measures an area; click copies the size; P switches
/// points and pixels. Esc closes either.
final class ScreenToolOverlay {
    enum Mode { case colour, measure }
    enum Result {
        case colour(RGBA, previous: RGBA?)
        case area(average: RGBA, darkest: RGBA, lightest: RGBA)
        case size(CGSize, pixels: Bool)
    }

    private static var current: ScreenToolOverlay?
    static var isShowing: Bool { current != nil }
    private var windows: [NSWindow] = []
    private let previousApp = NSWorkspace.shared.frontmostApplication
    private let done: (Result?) -> Void
    /// Colours picked with ⇧ in this session.
    var picks: [RGBA] = []

    private init(done: @escaping (Result?) -> Void) { self.done = done }

    static func show(frozen: [FrozenScreen], mode: Mode, pixels: Bool, done: @escaping (Result?) -> Void) {
        current?.finish(nil)
        let o = ScreenToolOverlay(done: done)
        current = o
        for f in frozen {
            let w = ToolWindow(contentRect: f.screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.level = .screenSaver
            w.isOpaque = true
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            w.acceptsMouseMovedEvents = true
            let v = ToolView(frozen: f, mode: mode, overlay: o, pixels: pixels)
            w.contentView = v
            w.isReleasedWhenClosed = false
            o.windows.append(w)
        }
        NSApp.activate()
        for w in o.windows { w.orderFrontRegardless() }
        (o.windows.first { $0.frame.contains(NSEvent.mouseLocation) } ?? o.windows.first)?.makeKey()
        NSCursor.crosshair.set()
    }

    func finish(_ r: Result?) {
        guard ScreenToolOverlay.current === self else { return }
        ScreenToolOverlay.current = nil
        for w in windows { w.orderOut(nil) }
        windows.removeAll()
        NSCursor.arrow.set()
        if let previousApp, previousApp.processIdentifier != getpid() { previousApp.activate() }
        done(r)
    }

    func redrawAll() { for w in windows { w.contentView?.needsDisplay = true } }
}

private final class ToolWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

/// The frozen screen's pixels, readable one by one.
final class PixelBuffer {
    let width: Int, height: Int
    private var data: [UInt8]

    init(_ image: CGImage) {
        width = image.width; height = image.height
        data = [UInt8](repeating: 0, count: width * height * 4)
        data.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            ctx?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    /// Top-left origin.
    func colour(_ x: Int, _ y: Int) -> RGBA {
        let x = min(max(0, x), width - 1), y = min(max(0, y), height - 1)
        let i = (y * width + x) * 4
        return RGBA(Double(data[i]) / 255, Double(data[i + 1]) / 255, Double(data[i + 2]) / 255)
    }

    func differs(_ x1: Int, _ y1: Int, _ x2: Int, _ y2: Int, tolerance: Int = 24) -> Bool {
        let a = (y1 * width + x1) * 4, b = (y2 * width + x2) * 4
        return abs(Int(data[a]) - Int(data[b])) + abs(Int(data[a + 1]) - Int(data[b + 1])) + abs(Int(data[a + 2]) - Int(data[b + 2])) > tolerance
    }

    /// Average, darkest and lightest colour in a pixel rectangle (top-left origin).
    func stats(_ r: CGRect) -> (RGBA, RGBA, RGBA) {
        let r = r.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !r.isEmpty else { return (.black, .black, .black) }
        var sr = 0.0, sg = 0.0, sb = 0.0, n = 0.0
        var dark = RGBA.white, light = RGBA.black
        var dl = 2.0, ll = -1.0
        let step = max(1, Int(sqrt(r.width * r.height / 250_000)))
        for y in stride(from: Int(r.minY), to: Int(r.maxY), by: step) {
            for x in stride(from: Int(r.minX), to: Int(r.maxX), by: step) {
                let c = colour(x, y)
                sr += c.r; sg += c.g; sb += c.b; n += 1
                let l = ColourMath.luminance(c)
                if l < dl { dl = l; dark = c }
                if l > ll { ll = l; light = c }
            }
        }
        return (RGBA(sr / n, sg / n, sb / n), dark, light)
    }
}

private final class ToolView: NSView {
    let frozen: FrozenScreen
    let mode: ScreenToolOverlay.Mode
    weak var overlay: ScreenToolOverlay?
    let pixels: PixelBuffer
    var showPixels: Bool
    private var pointer: CGPoint?
    private var dragStart: CGPoint?
    private var dragRect: CGRect?
    private var tracking: NSTrackingArea?

    init(frozen: FrozenScreen, mode: ScreenToolOverlay.Mode, overlay: ScreenToolOverlay, pixels: Bool) {
        self.frozen = frozen
        self.mode = mode
        self.overlay = overlay
        self.pixels = PixelBuffer(frozen.image)
        showPixels = pixels
        super.init(frame: CGRect(origin: .zero, size: frozen.screen.frame.size))
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    private var scale: CGFloat { frozen.scale }
    private func px(_ p: CGPoint) -> (Int, Int) { (Int(p.x * scale), Int(p.y * scale)) }

    override func mouseMoved(with event: NSEvent) { pointer = convert(event.locationInWindow, from: nil); needsDisplay = true }
    override func mouseExited(with event: NSEvent) { pointer = nil; needsDisplay = true }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        dragStart = convert(event.locationInWindow, from: nil)
        dragRect = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let s = dragStart else { return }
        let p = convert(event.locationInWindow, from: nil)
        pointer = p
        let r = CGRect(x: min(s.x, p.x), y: min(s.y, p.y), width: abs(p.x - s.x), height: abs(p.y - s.y))
        dragRect = r.width >= 3 || r.height >= 3 ? r : nil
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        defer { dragStart = nil }
        guard let overlay else { return }
        if let r = dragRect {
            dragRect = nil
            switch mode {
            case .colour:
                let (avg, dark, light) = pixels.stats(CGRect(x: r.minX * scale, y: r.minY * scale, width: r.width * scale, height: r.height * scale))
                overlay.finish(.area(average: avg, darkest: dark, lightest: light))
            case .measure:
                overlay.finish(.size(showPixels ? CGSize(width: r.width * scale, height: r.height * scale) : r.size, pixels: showPixels))
            }
            return
        }
        switch mode {
        case .colour:
            let (x, y) = px(p)
            let c = pixels.colour(x, y)
            let previous = overlay.picks.last
            if event.modifierFlags.contains(.shift) {
                overlay.picks.append(c)
                overlay.redrawAll()
            } else {
                overlay.finish(.colour(c, previous: previous))
            }
        case .measure:
            let m = edges(at: p)
            let size = CGSize(width: m.right - m.left, height: m.bottom - m.top)
            overlay.finish(.size(showPixels ? CGSize(width: size.width * scale, height: size.height * scale) : size, pixels: showPixels))
        }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: overlay?.finish(nil)
        case 35: showPixels.toggle(); needsDisplay = true      // P
        default: super.keyDown(with: event)
        }
    }

    /// Edges around a point, in points: how far the same colour runs left, right, up and down.
    private func edges(at p: CGPoint) -> (left: CGFloat, right: CGFloat, top: CGFloat, bottom: CGFloat) {
        let (x, y) = px(p)
        let w = pixels.width, h = pixels.height
        let cx = min(max(0, x), w - 1), cy = min(max(0, y), h - 1)
        let l = EdgeFinder.run(from: cx, cy, dx: -1, dy: 0, width: w, height: h) { pixels.differs(cx, cy, $0, $1) }
        let r = EdgeFinder.run(from: cx, cy, dx: 1, dy: 0, width: w, height: h) { pixels.differs(cx, cy, $0, $1) }
        let t = EdgeFinder.run(from: cx, cy, dx: 0, dy: -1, width: w, height: h) { pixels.differs(cx, cy, $0, $1) }
        let b = EdgeFinder.run(from: cx, cy, dx: 0, dy: 1, width: w, height: h) { pixels.differs(cx, cy, $0, $1) }
        return (CGFloat(cx - l) / scale, CGFloat(cx + r + 1) / scale, CGFloat(cy - t) / scale, CGFloat(cy + b + 1) / scale)
    }

    private func sizeText(_ s: CGSize) -> String {
        showPixels ? "\(Int((s.width * scale).rounded())) × \(Int((s.height * scale).rounded())) px"
                   : "\(Int(s.width.rounded())) × \(Int(s.height.rounded())) pt"
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(frozen.image, in: bounds)
        ctx.restoreGState()
        hint(ctx)
        if let r = dragRect {
            NSColor.white.setStroke()
            let path = NSBezierPath(rect: r.insetBy(dx: 0.5, dy: 0.5))
            path.lineWidth = 1
            path.setLineDash([5, 4], count: 2, phase: 0)
            path.stroke()
            label(mode == .colour ? L("Average colour of this area") : sizeText(r.size), at: CGPoint(x: r.midX, y: r.maxY + 8), ctx: ctx)
            return
        }
        guard let p = pointer else { return }
        switch mode {
        case .colour: loupe(at: p, ctx: ctx)
        case .measure: measure(at: p, ctx: ctx)
        }
    }

    private func hint(_ ctx: CGContext) {
        let text = mode == .colour
            ? L("Click to copy the colour · ⇧-click to pick and keep going (two picks show their contrast) · Drag for an area's average · Esc")
            : L("Move to measure between edges · Drag to measure an area · Click to copy the size · P: points or pixels · Esc")
        label(text, at: CGPoint(x: bounds.midX, y: 40), ctx: ctx)
    }

    private func label(_ text: String, at p: CGPoint, ctx: CGContext) {
        let s = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white])
        let size = s.size()
        var r = CGRect(x: p.x - size.width / 2 - 8, y: p.y, width: size.width + 16, height: size.height + 8)
        r.origin.x = min(max(4, r.minX), bounds.width - r.width - 4)
        r.origin.y = min(max(4, r.minY), bounds.height - r.height - 4)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
        s.draw(at: CGPoint(x: r.minX + 8, y: r.minY + 4))
    }

    private func loupe(at p: CGPoint, ctx: CGContext) {
        let (x, y) = px(p)
        let cells = 15, cell: CGFloat = 9
        let side = CGFloat(cells) * cell
        var origin = CGPoint(x: p.x + 24, y: p.y + 24)
        if origin.x + side > bounds.width { origin.x = p.x - 24 - side }
        if origin.y + side + 40 > bounds.height { origin.y = p.y - 24 - side - 40 }
        let box = CGRect(origin: origin, size: CGSize(width: side, height: side))
        for j in 0..<cells {
            for i in 0..<cells {
                pixels.colour(x - cells / 2 + i, y - cells / 2 + j).nsColor.setFill()
                CGRect(x: box.minX + CGFloat(i) * cell, y: box.minY + CGFloat(j) * cell, width: cell, height: cell).fill()
            }
        }
        NSColor.white.setStroke()
        NSBezierPath(rect: CGRect(x: box.minX + CGFloat(cells / 2) * cell, y: box.minY + CGFloat(cells / 2) * cell, width: cell, height: cell)).stroke()
        NSColor.black.withAlphaComponent(0.6).setStroke()
        NSBezierPath(rect: box).stroke()
        let c = pixels.colour(x, y)
        var text = ColourFormat.hex.format(c) + "   " + ColourFormat.rgb.format(c)
        if let first = overlay?.picks.last {
            let ratio = ColourMath.contrast(first, c)
            text += "\n" + String(format: L("Contrast with the picked colour: %.2f:1 (%@)"), ratio, L(ColourMath.rating(ratio)))
        }
        label(text, at: CGPoint(x: box.midX, y: box.maxY + 6), ctx: ctx)
    }

    private func measure(at p: CGPoint, ctx: CGContext) {
        let e = edges(at: p)
        ctx.setStrokeColor(NSColor.systemPink.cgColor)
        ctx.setLineWidth(1)
        ctx.strokeLineSegments(between: [CGPoint(x: e.left, y: p.y), CGPoint(x: e.right, y: p.y),
                                         CGPoint(x: p.x, y: e.top), CGPoint(x: p.x, y: e.bottom)])
        for (a, b) in [(CGPoint(x: e.left, y: p.y - 4), CGPoint(x: e.left, y: p.y + 4)), (CGPoint(x: e.right, y: p.y - 4), CGPoint(x: e.right, y: p.y + 4)),
                       (CGPoint(x: p.x - 4, y: e.top), CGPoint(x: p.x + 4, y: e.top)), (CGPoint(x: p.x - 4, y: e.bottom), CGPoint(x: p.x + 4, y: e.bottom))] {
            ctx.strokeLineSegments(between: [a, b])
        }
        label(sizeText(CGSize(width: e.right - e.left, height: e.bottom - e.top)), at: CGPoint(x: p.x + 60, y: p.y + 14), ctx: ctx)
    }
}

extension RGBA {
    var nsColor: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }
    init(_ c: NSColor) {
        let s = c.usingColorSpace(.sRGB) ?? .black
        self.init(s.redComponent, s.greenComponent, s.blueComponent, s.alphaComponent)
    }

    /// A small square of this colour, for previews and menus.
    func swatch(_ side: CGFloat = 40) -> NSImage {
        NSImage(size: CGSize(width: side, height: side), flipped: false) { r in
            self.nsColor.setFill()
            NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6).fill()
            NSColor.black.withAlphaComponent(0.2).setStroke()
            NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6).stroke()
            return true
        }
    }
}
