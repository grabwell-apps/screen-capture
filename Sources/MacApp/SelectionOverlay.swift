import AppKit
import CaptureCore

/// What the area chooser is for; it changes the hint, the outline colour, and whether the area can be adjusted.
enum SelectionPurpose: Equatable {
    case screenshot, text, record, scroll, pin, delayed, edit
    /// Choose an area, adjust it, then pick what to do from a bar under it.
    case allInOne

    var hint: String {
        switch self {
        case .screenshot, .pin, .edit: return L("Drag to capture an area · Click a window · Space for the whole screen · Esc to cancel")
        case .text: return L("Drag over the text to copy · Click a window · Esc to cancel")
        case .record: return L("Drag the area to record · Click a window · Space for the whole screen · Esc to cancel")
        case .scroll: return L("Drag over the part that scrolls · Esc to cancel")
        case .delayed: return L("Choose the area; it's captured after the countdown · Esc to cancel")
        case .allInOne: return L("Drag an area or click a window, adjust it, then choose what to do · Esc to cancel")
        }
    }
    var color: NSColor {
        switch self {
        case .screenshot, .pin, .delayed, .allInOne, .edit: return .controlAccentColor
        case .text: return .systemGreen
        case .record: return .systemRed
        case .scroll: return .systemOrange
        }
    }
}

/// The area the user chose.
struct Selection {
    let frozen: FrozenScreen
    /// In the screen's own points, bottom-left origin.
    let rect: CGRect
    let wholeScreen: Bool
    /// The window that was clicked, if any.
    let window: WindowInfo?
    /// In All-in-One, the action picked from the bar.
    var action: SelectionPurpose? = nil

    var image: CGImage? {
        frozen.image.cropped(toPixels: Geometry.pixelCrop(rect, viewSize: frozen.screen.frame.size,
                                                          imageSize: CGSize(width: frozen.image.width, height: frozen.image.height)))
    }
    /// The area in global top-left points (for "capture last area again").
    var globalTopLeft: [Double] {
        let f = frozen.screen.frame, mainHeight = NSScreen.screens.first?.frame.height ?? f.height
        let global = rect.offsetBy(dx: f.minX, dy: f.minY)
        return [global.minX, mainHeight - global.maxY, global.width, global.height]
    }
    /// The area in the display's top-left points (for live capture and recording).
    var displayTopLeft: CGRect { Geometry.topLeft(rect, viewHeight: frozen.screen.frame.height) }
    /// The area in AppKit global coordinates.
    var global: CGRect { rect.offsetBy(dx: frozen.screen.frame.minX, dy: frozen.screen.frame.minY) }
}

/// Full-screen windows (one per screen) showing the frozen screens, dimmed, where the user drags an area or
/// clicks a window. Closing puts the app that was in front back in front, so a paste goes where the user was.
final class SelectionOverlay {
    private static var current: SelectionOverlay?
    private var windows: [OverlayWindow] = []
    private let done: (Selection?) -> Void
    private let previousApp: NSRunningApplication?
    private var finished = false

    static var isShowing: Bool { current != nil }

    struct Options {
        var magnifier = true
        var snap = true
    }

    static func show(frozen: [FrozenScreen], windows: [WindowInfo], purpose: SelectionPurpose, options: Options,
                     done: @escaping (Selection?) -> Void) {
        current?.finish(nil)
        let overlay = SelectionOverlay(done: done)
        current = overlay
        for f in frozen {
            let w = OverlayWindow(frozen: f, windows: windows, purpose: purpose, options: options) { [weak overlay] s in
                overlay?.finish(s)
            }
            overlay.windows.append(w)
        }
        NSApp.activate()
        let mouse = NSEvent.mouseLocation
        for w in overlay.windows { w.orderFrontRegardless() }
        (overlay.windows.first { $0.frame.contains(mouse) } ?? overlay.windows.first)?.makeKey()
        NSCursor.crosshair.set()
    }

    private init(done: @escaping (Selection?) -> Void) {
        self.done = done
        previousApp = NSWorkspace.shared.frontmostApplication
    }

    private func finish(_ s: Selection?) {
        guard !finished else { return }
        finished = true
        for w in windows { w.orderOut(nil) }
        windows.removeAll()
        SelectionOverlay.current = nil
        NSCursor.arrow.set()
        if let previousApp, previousApp.processIdentifier != getpid() { previousApp.activate() }
        done(s)
    }
}

private final class OverlayWindow: NSWindow {
    init(frozen: FrozenScreen, windows: [WindowInfo], purpose: SelectionPurpose, options: SelectionOverlay.Options,
         done: @escaping (Selection?) -> Void) {
        super.init(contentRect: frozen.screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        setFrame(frozen.screen.frame, display: false)
        level = .screenSaver
        isOpaque = true
        hasShadow = false
        backgroundColor = .black
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        // Windows on this screen, in this screen's coordinates.
        let origin = frozen.screen.frame.origin
        let local = windows.compactMap { w -> WindowInfo? in
            let r = w.frame.offsetBy(dx: -origin.x, dy: -origin.y).intersection(CGRect(origin: .zero, size: frozen.screen.frame.size))
            return r.isEmpty ? nil : WindowInfo(frame: r, owner: w.owner, title: w.title, windowID: w.windowID)
        }
        contentView = OverlayView(frozen: frozen, windows: local, purpose: purpose, options: options, done: done)
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// The actions under an adjustable area (All-in-One).
private let barActions: [(SelectionPurpose, String, String, String)] = [
    (.screenshot, "camera.viewfinder", "Screenshot", "↩"),
    (.edit, "pencil.tip.crop.circle", "Edit", "E"),
    (.text, "text.viewfinder", "Copy Text", "T"),
    (.pin, "pin", "Pin", "P"),
    (.scroll, "arrow.up.and.down.text.horizontal", "Scrolling", "S"),
    (.record, "record.circle", "Record", "R"),
]

private final class OverlayView: NSView {
    let frozen: FrozenScreen
    let windows: [WindowInfo]
    let purpose: SelectionPurpose
    let options: SelectionOverlay.Options
    let done: (Selection?) -> Void
    private var start: CGPoint?
    private var dragRect: CGRect?
    private var mouse: CGPoint?
    private var hovered: WindowInfo?

    // All-in-One: the chosen area stays adjustable until an action is picked.
    private var adjusting: CGRect?
    private var adjustingWindow: WindowInfo?
    private enum Grab { case move, edge(left: Bool, right: Bool, bottom: Bool, top: Bool) }
    private var grab: Grab?
    private var grabStart: (CGPoint, CGRect)?
    private var barButtons: [(CGRect, SelectionPurpose)] = []

    init(frozen: FrozenScreen, windows: [WindowInfo], purpose: SelectionPurpose, options: SelectionOverlay.Options,
         done: @escaping (Selection?) -> Void) {
        self.frozen = frozen; self.windows = windows; self.purpose = purpose; self.options = options; self.done = done
        super.init(frame: CGRect(origin: .zero, size: frozen.screen.frame.size))
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect, .cursorUpdate],
                                       owner: self, userInfo: nil))
        let m = NSEvent.mouseLocation, f = frozen.screen.frame
        if f.contains(m) { mouse = CGPoint(x: m.x - f.minX, y: m.y - f.minY) }
        hovered = mouse.flatMap(windowAt)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }

    private func windowAt(_ p: CGPoint) -> WindowInfo? { windows.first { $0.frame.contains(p) } }

    /// Pulls a point onto a nearby window edge (within 8 points), so areas line up with windows exactly.
    private func snapped(_ p: CGPoint) -> CGPoint {
        guard options.snap else { return p }
        var best = p
        var dx: CGFloat = 8, dy: CGFloat = 8
        for w in windows {
            for x in [w.frame.minX, w.frame.maxX] where abs(x - p.x) < dx && p.y >= w.frame.minY - 8 && p.y <= w.frame.maxY + 8 {
                dx = abs(x - p.x); best.x = x
            }
            for y in [w.frame.minY, w.frame.maxY] where abs(y - p.y) < dy && p.x >= w.frame.minX - 8 && p.x <= w.frame.maxX + 8 {
                dy = abs(y - p.y); best.y = y
            }
        }
        return best
    }

    private func finish(_ rect: CGRect, whole: Bool, window: WindowInfo?, action: SelectionPurpose? = nil) {
        if purpose == .allInOne && action == nil {
            adjusting = rect.integral.intersection(bounds)
            adjustingWindow = window
            needsDisplay = true
            return
        }
        done(Selection(frozen: frozen, rect: rect.integral.intersection(bounds), wholeScreen: whole, window: window, action: action))
    }

    // MARK: Input

    override func mouseMoved(with event: NSEvent) {
        mouse = convert(event.locationInWindow, from: nil)
        hovered = windowAt(mouse!)
        NSCursor.crosshair.set()
        needsDisplay = true
    }
    override func mouseExited(with event: NSEvent) { mouse = nil; needsDisplay = true }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let r = adjusting {
            if let hit = barButtons.first(where: { $0.0.contains(p) }) {
                return done(Selection(frozen: frozen, rect: r, wholeScreen: r == bounds, window: adjustingWindow, action: hit.1))
            }
            if event.clickCount == 2, r.contains(p) {
                return done(Selection(frozen: frozen, rect: r, wholeScreen: r == bounds, window: adjustingWindow, action: .screenshot))
            }
            let near: CGFloat = 8
            let left = abs(p.x - r.minX) < near, right = abs(p.x - r.maxX) < near
            let bottom = abs(p.y - r.minY) < near, top = abs(p.y - r.maxY) < near
            let inside = r.insetBy(dx: -near, dy: -near).contains(p)
            if inside && (left || right || bottom || top) {
                grab = .edge(left: left, right: right, bottom: bottom, top: top)
            } else if r.contains(p) {
                grab = .move
            } else {
                grab = nil
                adjusting = nil
                adjustingWindow = nil
            }
            grabStart = (p, r)
            if grab != nil { return }
        }
        start = snapped(p)
        dragRect = nil
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        mouse = p
        if let grab, let (from, r) = grabStart {
            var n = r
            let d = CGPoint(x: p.x - from.x, y: p.y - from.y)
            switch grab {
            case .move:
                n.origin = CGPoint(x: min(max(0, r.minX + d.x), bounds.width - r.width), y: min(max(0, r.minY + d.y), bounds.height - r.height))
            case let .edge(left, right, bottom, top):
                var minX = r.minX, maxX = r.maxX, minY = r.minY, maxY = r.maxY
                let q = snapped(p)
                if left { minX = min(q.x, maxX - 4) }
                if right { maxX = max(q.x, minX + 4) }
                if bottom { minY = min(q.y, maxY - 4) }
                if top { maxY = max(q.y, minY + 4) }
                n = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            }
            adjusting = n.intersection(bounds)
            adjustingWindow = nil
            needsDisplay = true
            return
        }
        guard let start else { return }
        let q = snapped(p)
        if dragRect != nil || hypot(q.x - start.x, q.y - start.y) > 3 {
            var r = Geometry.rect(from: start, to: q, in: bounds)
            if event.modifierFlags.contains(.shift) {   // ⇧ keeps it square
                let side = max(r.width, r.height)
                r = Geometry.rect(from: start, to: CGPoint(x: start.x + (q.x >= start.x ? side : -side),
                                                           y: start.y + (q.y >= start.y ? side : -side)), in: bounds)
            }
            dragRect = r
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if grab != nil { grab = nil; grabStart = nil; return }
        guard start != nil else { return }
        defer { start = nil }
        if let r = dragRect, r.width >= 3, r.height >= 3 {
            dragRect = nil
            return finish(r, whole: false, window: nil)
        }
        dragRect = nil
        let p = convert(event.locationInWindow, from: nil)
        if let w = windowAt(p) {
            finish(w.frame, whole: false, window: w)
        } else {
            finish(bounds, whole: true, window: nil)
        }
    }

    override func rightMouseDown(with event: NSEvent) { done(nil) }

    override func keyDown(with event: NSEvent) {
        if var r = adjusting {
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            let resize = event.modifierFlags.contains(.option)
            switch event.keyCode {
            case 123: if resize { r.size.width = max(4, r.width - step) } else { r.origin.x -= step }
            case 124: if resize { r.size.width += step } else { r.origin.x += step }
            case 125: if resize { r.origin.y += step; r.size.height = max(4, r.height - step) } else { r.origin.y -= step }
            case 126: if resize { r.size.height += step } else { r.origin.y += step }
            case 36, 76: return done(Selection(frozen: frozen, rect: r, wholeScreen: r == bounds, window: adjustingWindow, action: .screenshot))
            case 53: return done(nil)
            default:
                let key = event.charactersIgnoringModifiers?.uppercased() ?? ""
                if let a = barActions.first(where: { $0.3 == key }) {
                    return done(Selection(frozen: frozen, rect: r, wholeScreen: r == bounds, window: adjustingWindow, action: a.0))
                }
                return super.keyDown(with: event)
            }
            adjusting = r.intersection(bounds)
            adjustingWindow = nil
            needsDisplay = true
            return
        }
        switch event.keyCode {
        case 53: done(nil)                                                  // Esc
        case 49, 36, 76: finish(bounds, whole: true, window: nil)           // Space, Return
        default: super.keyDown(with: event)
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.interpolationQuality = .high
        ctx.draw(frozen.image, in: bounds)

        let hole = adjusting ?? dragRect ?? (start == nil ? hovered?.frame : nil)
        let dim = NSBezierPath(rect: bounds)
        if let hole { dim.append(NSBezierPath(rect: hole)); dim.windingRule = .evenOdd }
        NSColor.black.withAlphaComponent(0.35).setFill()
        dim.fill()

        barButtons = []
        if let hole {
            let isHover = adjusting == nil && dragRect == nil
            let outline = NSBezierPath(rect: hole.insetBy(dx: -0.5, dy: -0.5))
            outline.lineWidth = isHover ? 3 : 1.5
            purpose.color.setStroke()
            outline.stroke()
            if isHover { purpose.color.withAlphaComponent(0.08).setFill(); NSBezierPath(rect: hole).fill() }
            drawSizeLabel(for: hole, window: isHover ? hovered : adjustingWindow)
            if adjusting != nil { drawHandles(hole); drawBar(under: hole) }
        } else if let mouse {
            // Guide lines through the pointer.
            NSColor.white.withAlphaComponent(0.35).setStroke()
            let guide = NSBezierPath()
            guide.move(to: CGPoint(x: 0, y: mouse.y + 0.5)); guide.line(to: CGPoint(x: bounds.maxX, y: mouse.y + 0.5))
            guide.move(to: CGPoint(x: mouse.x + 0.5, y: 0)); guide.line(to: CGPoint(x: mouse.x + 0.5, y: bounds.maxY))
            guide.lineWidth = 1
            guide.stroke()
        }
        if start == nil && dragRect == nil && adjusting == nil { drawHint() }
        if options.magnifier, adjusting == nil, let mouse { drawMagnifier(at: mouse, ctx: ctx) }
    }

    private func drawHandles(_ r: CGRect) {
        let size: CGFloat = 8
        for x in [r.minX, r.midX, r.maxX] {
            for y in [r.minY, r.midY, r.maxY] where !(x == r.midX && y == r.midY) {
                let h = CGRect(x: x - size / 2, y: y - size / 2, width: size, height: size)
                NSColor.white.setFill()
                NSBezierPath(ovalIn: h).fill()
                purpose.color.setStroke()
                NSBezierPath(ovalIn: h).stroke()
            }
        }
    }

    private func drawBar(under r: CGRect) {
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let items = barActions.map { a -> (SelectionPurpose, NSImage?, String, CGFloat) in
            let label = L(a.2) + "  " + a.3
            let w = (label as NSString).size(withAttributes: attrs).width + 40
            return (a.0, NSImage(systemSymbolName: a.1, accessibilityDescription: nil), label, w)
        }
        let total = items.map(\.3).reduce(0, +) + 12
        var bar = CGRect(x: r.midX - total / 2, y: r.minY - 48, width: total, height: 36)
        if bar.minY < 8 { bar.origin.y = min(r.maxY + 12, bounds.maxY - 44) }
        if bar.minY < 8 { bar.origin.y = r.minY + 12 }
        bar.origin.x = min(max(8, bar.minX), bounds.maxX - bar.width - 8)
        NSColor.black.withAlphaComponent(0.8).setFill()
        NSBezierPath(roundedRect: bar, xRadius: 10, yRadius: 10).fill()
        var x = bar.minX + 6
        for (action, image, label, w) in items {
            let button = CGRect(x: x, y: bar.minY + 4, width: w, height: 28)
            if let mouse, button.contains(mouse) {
                NSColor.white.withAlphaComponent(0.15).setFill()
                NSBezierPath(roundedRect: button, xRadius: 6, yRadius: 6).fill()
            }
            if let image {
                let tinted = image.copy() as! NSImage
                tinted.isTemplate = true
                NSGraphicsContext.saveGraphicsState()
                let ir = CGRect(x: button.minX + 8, y: button.midY - 8, width: 16, height: 16)
                tinted.draw(in: ir)
                NSColor.white.set()
                ir.fill(using: .sourceAtop)
                NSGraphicsContext.restoreGraphicsState()
            }
            (label as NSString).draw(at: CGPoint(x: button.minX + 30, y: button.midY - 8), withAttributes: attrs)
            barButtons.append((button, action))
            x += w
        }
    }

    private func drawSizeLabel(for r: CGRect, window: WindowInfo?) {
        let px = Geometry.pixelCrop(r, viewSize: bounds.size, imageSize: CGSize(width: frozen.image.width, height: frozen.image.height))
        var text = "\(Int(px.width)) × \(Int(px.height))"
        if let window {
            let name = [window.owner, window.title].filter { !$0.isEmpty }.joined(separator: " — ")
            if !name.isEmpty { text = String(name.prefix(60)) + " · " + text }
        }
        let below = adjusting != nil ? r.maxY + 6 : r.minY - 26
        drawLabel(text, at: CGPoint(x: r.minX, y: below), within: bounds)
    }

    private func drawHint() {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white]
        let size = (purpose.hint as NSString).size(withAttributes: attrs)
        drawLabel(purpose.hint, at: CGPoint(x: (bounds.width - size.width) / 2 - 10, y: bounds.maxY - 90), within: bounds, size: 13)
    }

    private func drawLabel(_ text: String, at p: CGPoint, within area: CGRect, size: CGFloat = 12) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium),
                                                     .foregroundColor: NSColor.white]
        let s = (text as NSString).size(withAttributes: attrs)
        var box = CGRect(x: p.x, y: p.y, width: s.width + 20, height: s.height + 8)
        box.origin.x = min(max(area.minX + 4, box.minX), area.maxX - box.width - 4)
        box.origin.y = min(max(area.minY + 4, box.minY), area.maxY - box.height - 4)
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6).fill()
        (text as NSString).draw(at: CGPoint(x: box.minX + 10, y: box.minY + 4), withAttributes: attrs)
    }

    /// An 8× view of the pixels around the pointer, with the centre pixel outlined, for exact edges.
    private func drawMagnifier(at p: CGPoint, ctx: CGContext) {
        let side: CGFloat = 128, zoom: CGFloat = 8
        let scale = frozen.scale
        let pointsShown = side / zoom
        let srcPt = CGRect(x: p.x - pointsShown / 2, y: p.y - pointsShown / 2, width: pointsShown, height: pointsShown)
        let px = Geometry.pixelCrop(srcPt, viewSize: bounds.size, imageSize: CGSize(width: frozen.image.width, height: frozen.image.height))
        guard let piece = frozen.image.cropping(to: px) else { return }
        var box = CGRect(x: p.x + 24, y: p.y - 24 - side, width: side, height: side)
        if box.maxX > bounds.maxX - 4 { box.origin.x = p.x - 24 - side }
        if box.minY < bounds.minY + 4 { box.origin.y = p.y + 24 }
        ctx.saveGState()
        let clip = NSBezierPath(roundedRect: box, xRadius: 10, yRadius: 10)
        clip.addClip()
        ctx.interpolationQuality = .none
        // Keep the drawn piece aligned with the requested area even when it was clipped at a screen edge.
        let drawn = CGRect(x: box.minX + (CGFloat(px.minX) / scale - srcPt.minX) * zoom,
                           y: box.minY + ((CGFloat(frozen.image.height) - px.maxY) / scale - srcPt.minY) * zoom,
                           width: px.width / scale * zoom, height: px.height / scale * zoom)
        NSColor.black.setFill(); box.fill()
        ctx.draw(piece, in: drawn)
        ctx.restoreGState()
        NSColor.white.setStroke()
        clip.lineWidth = 2
        clip.stroke()
        let cell = CGRect(x: box.midX - zoom / 2, y: box.midY - zoom / 2, width: zoom, height: zoom)
        let c = NSBezierPath(rect: cell)
        purpose.color.setStroke()
        c.lineWidth = 1.5
        c.stroke()
        let gx = Int(p.x * scale), gy = Int((bounds.height - p.y) * scale)
        drawLabel("\(gx), \(gy)", at: CGPoint(x: box.minX, y: box.minY - 24), within: bounds, size: 11)
    }
}
