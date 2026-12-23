import AVFoundation
import AppKit
import CaptureCore

/// Layers drawn over the screen while recording, and recorded with it: ripples where the mouse is clicked, a halo
/// around the pointer, the keys pressed, and drawing on the screen. One click-through window per recorded screen.
final class RecordingOverlay {
    private var windows: [OverlayLayerWindow] = []
    private var monitors: [Any] = []
    private var timer: Timer?
    let showClicks: Bool, highlightPointer: Bool, showKeys: Bool
    var drawFadeSeconds: Double

    init(showClicks: Bool, highlightPointer: Bool, showKeys: Bool, drawFadeSeconds: Double) {
        self.showClicks = showClicks
        self.highlightPointer = highlightPointer
        self.showKeys = showKeys
        self.drawFadeSeconds = drawFadeSeconds
    }

    /// Window numbers to keep in the recording.
    var windowIDs: [CGWindowID] { windows.map { CGWindowID($0.windowNumber) } }

    /// Keys can only be seen with the Accessibility permission (macOS's rule for reading other apps' keys).
    static var canSeeKeys: Bool { System.selfTest ? true : AXIsProcessTrusted() }

    func show(on screens: [NSScreen]) {
        if System.selfTest { return System.record("recording overlay \(showClicks) \(highlightPointer) \(showKeys)") }
        for s in screens {
            let w = OverlayLayerWindow(screen: s, overlay: self)
            w.orderFrontRegardless()
            windows.append(w)
        }
        if showClicks {
            monitors.append(NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
                self?.click(at: NSEvent.mouseLocation, right: e.type == .rightMouseDown)
            } as Any)
        }
        if highlightPointer {
            monitors.append(NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged]) { [weak self] _ in
                self?.redraw()
            } as Any)
        }
        if showKeys {
            monitors.append(NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in self?.key(e) } as Any)
        }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func hide() {
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors.removeAll()
        timer?.invalidate(); timer = nil
        for w in windows { w.orderOut(nil) }
        windows.removeAll()
    }

    // MARK: State drawn by the windows (global AppKit coordinates)

    struct Ripple { let point: CGPoint; let right: Bool; let born: Date }
    struct Stroke { var points: [CGPoint]; var colour: NSColor; var finished: Date? }
    private(set) var ripples: [Ripple] = []
    private(set) var caption = ""
    private(set) var captionTime = Date.distantPast
    private(set) var strokes: [Stroke] = []
    private(set) var drawing = false
    var drawColour = NSColor.systemRed

    func click(at p: CGPoint, right: Bool) {
        ripples.append(Ripple(point: p, right: right, born: Date()))
        redraw()
    }

    func key(_ e: NSEvent) {
        let f = e.modifierFlags
        let c = KeyCaption.caption(characters: e.charactersIgnoringModifiers ?? "", keyCode: e.keyCode, command: f.contains(.command),
                                   option: f.contains(.option), control: f.contains(.control), shift: f.contains(.shift))
        let shortcut = KeyCaption.isShortcut(command: f.contains(.command), control: f.contains(.control), option: f.contains(.option), keyCode: e.keyCode)
        // Typing runs on as words; a shortcut replaces what's shown.
        if shortcut || Date().timeIntervalSince(captionTime) > 1.5 { caption = c } else { caption = String((caption + c).suffix(40)) }
        captionTime = Date()
        redraw()
    }

    // MARK: Drawing on the screen

    /// Turns drawing on: the windows take the mouse, the pointer becomes a pen. Esc or the shortcut again stops.
    func setDrawing(_ on: Bool) {
        drawing = on
        for w in windows {
            w.ignoresMouseEvents = !on
            if on { w.makeKeyAndOrderFront(nil) }
        }
        if on { NSApp.activate(); NSCursor.crosshair.set() } else { NSCursor.arrow.set() }
        redraw()
    }

    func beginStroke(_ p: CGPoint) { strokes.append(Stroke(points: [p], colour: drawColour, finished: nil)); redraw() }
    func continueStroke(_ p: CGPoint) { guard !strokes.isEmpty else { return }; strokes[strokes.count - 1].points.append(p); redraw() }
    func endStroke() { guard !strokes.isEmpty else { return }; strokes[strokes.count - 1].finished = Date() }
    func clearDrawing() { strokes.removeAll(); redraw() }

    private func tick() {
        let now = Date()
        ripples.removeAll { now.timeIntervalSince($0.born) > 0.6 }
        if drawFadeSeconds > 0 { strokes.removeAll { $0.finished.map { now.timeIntervalSince($0) > drawFadeSeconds + 0.5 } ?? false } }
        if !ripples.isEmpty || !strokes.isEmpty || (showKeys && now.timeIntervalSince(captionTime) < 2.5) || highlightPointer { redraw() }
    }

    private func redraw() { for w in windows { w.contentView?.needsDisplay = true } }

    fileprivate func draw(in view: NSView, screenFrame: CGRect) {
        let now = Date()
        func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - screenFrame.minX, y: p.y - screenFrame.minY) }
        if highlightPointer {
            let p = local(NSEvent.mouseLocation)
            NSColor.systemYellow.withAlphaComponent(0.35).setFill()
            NSBezierPath(ovalIn: CGRect(x: p.x - 22, y: p.y - 22, width: 44, height: 44)).fill()
        }
        for r in ripples {
            let t = now.timeIntervalSince(r.born) / 0.6
            let radius = 10 + 26 * t
            let p = local(r.point)
            let path = NSBezierPath(ovalIn: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2))
            path.lineWidth = 3
            (r.right ? NSColor.systemBlue : NSColor.systemRed).withAlphaComponent(0.8 * (1 - t)).setStroke()
            path.stroke()
        }
        for s in strokes {
            var alpha: CGFloat = 1
            if drawFadeSeconds > 0, let f = s.finished {
                let age = now.timeIntervalSince(f)
                if age > drawFadeSeconds { alpha = max(0, 1 - (age - drawFadeSeconds) / 0.5) }
            }
            let path = NSBezierPath()
            path.lineWidth = 5
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            for (i, p) in s.points.enumerated() { i == 0 ? path.move(to: local(p)) : path.line(to: local(p)) }
            s.colour.withAlphaComponent(alpha).setStroke()
            path.stroke()
        }
        if showKeys, !caption.isEmpty, now.timeIntervalSince(captionTime) < 2.5, screenFrame.contains(NSEvent.mouseLocation) || NSScreen.screens.count == 1 {
            let fade = max(0, min(1, (2.5 - now.timeIntervalSince(captionTime)) / 0.5))
            let s = NSAttributedString(string: caption, attributes: [.font: NSFont.systemFont(ofSize: 32, weight: .semibold),
                                                                     .foregroundColor: NSColor.white.withAlphaComponent(fade)])
            let size = s.size()
            let r = CGRect(x: view.bounds.midX - size.width / 2 - 18, y: 70, width: size.width + 36, height: size.height + 16)
            NSColor.black.withAlphaComponent(0.7 * fade).setFill()
            NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12).fill()
            s.draw(at: CGPoint(x: r.minX + 18, y: r.minY + 8))
        }
        if drawing {
            let s = NSAttributedString(string: L("Drawing on the screen · Esc to stop · C clears · 1–5 colours"),
                                       attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white])
            let size = s.size()
            let r = CGRect(x: view.bounds.midX - size.width / 2 - 10, y: view.bounds.height - 60, width: size.width + 20, height: size.height + 8)
            NSColor.black.withAlphaComponent(0.7).setFill()
            NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
            s.draw(at: CGPoint(x: r.minX + 10, y: r.minY + 4))
        }
    }
}

private final class OverlayLayerWindow: NSWindow {
    weak var overlay: RecordingOverlay?

    init(screen: NSScreen, overlay: RecordingOverlay) {
        self.overlay = overlay
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        ignoresMouseEvents = true
        level = .screenSaver
        hasShadow = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        contentView = LayerView(frame: CGRect(origin: .zero, size: screen.frame.size))
    }

    override var canBecomeKey: Bool { true }

    private final class LayerView: NSView {
        override func draw(_ dirtyRect: NSRect) {
            guard let w = window as? OverlayLayerWindow else { return }
            w.overlay?.draw(in: self, screenFrame: w.frame)
        }
        override func mouseDown(with event: NSEvent) { (window as? OverlayLayerWindow)?.overlay?.beginStroke(NSEvent.mouseLocation) }
        override func mouseDragged(with event: NSEvent) { (window as? OverlayLayerWindow)?.overlay?.continueStroke(NSEvent.mouseLocation) }
        override func mouseUp(with event: NSEvent) { (window as? OverlayLayerWindow)?.overlay?.endStroke() }
        override var acceptsFirstResponder: Bool { true }
        override func keyDown(with event: NSEvent) {
            guard let o = (window as? OverlayLayerWindow)?.overlay else { return }
            let colours: [NSColor] = [.systemRed, .systemYellow, .systemGreen, .systemBlue, .white]
            switch event.charactersIgnoringModifiers {
            case "\u{1b}": o.setDrawing(false)
            case "c", "C": o.clearDrawing()
            case let c? where Int(c).map { (1...5).contains($0) } == true: o.drawColour = colours[Int(c)! - 1]
            default: super.keyDown(with: event)
            }
            if event.keyCode == 53 { o.setDrawing(false) }
        }
    }
}

/// A floating camera picture the user can drag anywhere; recorded with the screen.
final class CameraBubble: NSObject {
    private var window: NSPanel?
    private var session: AVCaptureSession?

    var windowID: CGWindowID? { window.map { CGWindowID($0.windowNumber) } }

    /// Shows the bubble; `done(false)` if the camera can't be used (no camera, or permission refused).
    func show(size: CGFloat, circle: Bool, near rect: CGRect, done: @escaping (Bool) -> Void) {
        if System.selfTest { System.record("camera bubble"); return done(true) }
        let start = { [self] in
            guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device) else { return done(false) }
            let s = AVCaptureSession()
            s.sessionPreset = .medium
            guard s.canAddInput(input) else { return done(false) }
            s.addInput(input)
            let p = NSPanel(contentRect: CGRect(x: rect.maxX - size - 24, y: rect.minY + 24, width: size, height: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.level = .floating
            p.isMovableByWindowBackground = true
            p.hasShadow = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let v = NSView(frame: CGRect(x: 0, y: 0, width: size, height: size))
            v.wantsLayer = true
            v.layer?.cornerRadius = circle ? size / 2 : 18
            v.layer?.masksToBounds = true
            v.layer?.borderWidth = 3
            v.layer?.borderColor = NSColor.white.withAlphaComponent(0.9).cgColor
            let preview = AVCaptureVideoPreviewLayer(session: s)
            preview.videoGravity = .resizeAspectFill
            preview.frame = v.bounds
            // Mirrored, as people expect to see themselves.
            preview.connection?.automaticallyAdjustsVideoMirroring = false
            preview.connection?.isVideoMirrored = true
            v.layer?.addSublayer(preview)
            p.contentView = v
            p.orderFrontRegardless()
            window = p
            session = s
            DispatchQueue.global(qos: .userInitiated).async { s.startRunning() }
            done(true)
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: start()
        case .notDetermined: AVCaptureDevice.requestAccess(for: .video) { ok in DispatchQueue.main.async { ok ? start() : done(false) } }
        default: done(false)
        }
    }

    func hide() {
        let s = session
        DispatchQueue.global().async { s?.stopRunning() }
        session = nil
        window?.orderOut(nil)
        window = nil
    }
}
