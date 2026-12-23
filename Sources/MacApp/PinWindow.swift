import AppKit
import CaptureCore
import UniformTypeIdentifiers

/// A screenshot pinned on top of everything: move it by dragging, zoom with the scroll wheel or a pinch, ⌘C copies,
/// Esc or a double-click closes it. The right-click menu has opacity, copy, save and close.
final class PinWindow: NSPanel {
    private static var open: [PinWindow] = []
    let image: CGImage
    private let pointSize: CGSize
    private var zoom: CGFloat = 1

    static var count: Int { open.count }

    @discardableResult
    static func pin(_ image: CGImage, scale: CGFloat, near point: CGPoint? = nil) -> PinWindow? {
        if System.selfTest { System.record("pin \(image.width)x\(image.height)"); return nil }
        let w = PinWindow(image: image, scale: scale)
        let screen = NSScreen.screens.first { $0.frame.contains(point ?? NSEvent.mouseLocation) } ?? NSScreen.main
        var frame = w.frame
        if let p = point {
            frame.origin = CGPoint(x: p.x, y: p.y - frame.height)
        } else if let vf = screen?.visibleFrame {
            frame.origin = CGPoint(x: vf.midX - frame.width / 2, y: vf.midY - frame.height / 2)
        }
        if let vf = screen?.visibleFrame {
            frame.origin.x = min(max(vf.minX, frame.minX), vf.maxX - min(frame.width, vf.width))
            frame.origin.y = min(max(vf.minY, frame.minY), vf.maxY - min(frame.height, vf.height))
        }
        w.setFrame(frame, display: true)
        w.orderFrontRegardless()
        w.makeKey()
        open.append(w)
        return w
    }

    static func closeAll() { for w in open { w.orderOut(nil) }; open.removeAll() }

    init(image: CGImage, scale: CGFloat) {
        self.image = image
        let s = max(scale, 1)
        var size = CGSize(width: CGFloat(image.width) / s, height: CGFloat(image.height) / s)
        // Big captures start smaller so they don't cover the screen.
        if let vf = NSScreen.main?.visibleFrame, size.width > vf.width * 0.6 || size.height > vf.height * 0.6 {
            let f = min(vf.width * 0.6 / size.width, vf.height * 0.6 / size.height)
            size = CGSize(width: size.width * f, height: size.height * f)
            zoom = f
        }
        pointSize = CGSize(width: CGFloat(image.width) / s, height: CGFloat(image.height) / s)
        super.init(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel, .resizable],
                   backing: .buffered, defer: false)
        level = .floating
        isMovableByWindowBackground = true
        hasShadow = true
        isOpaque = false
        backgroundColor = .clear
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        contentAspectRatio = size
        let view = PinView(image: image)
        view.owner = self
        contentView = view
    }

    override var canBecomeKey: Bool { true }

    func setZoom(_ z: CGFloat) {
        zoom = min(max(z, 0.1), 8)
        let center = CGPoint(x: frame.midX, y: frame.midY)
        let size = CGSize(width: pointSize.width * zoom, height: pointSize.height * zoom)
        setFrame(CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height), display: true)
    }

    override func scrollWheel(with event: NSEvent) { setZoom(zoom * (event.scrollingDeltaY > 0 ? 1.06 : 1 / 1.06)) }
    override func magnify(with event: NSEvent) { setZoom(zoom * (1 + event.magnification)) }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { return closePin() }
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "c" { copyImage(); return }
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "w" { return closePin() }
        if event.charactersIgnoringModifiers == "0" { return setZoom(1) }
        super.keyDown(with: event)
    }

    @objc func closePin() {
        orderOut(nil)
        PinWindow.open.removeAll { $0 === self }
    }
    @objc func copyImage() { Clipboard.copyImage(image) }
    @objc func saveImage() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = FileNaming.name(pattern: "Pinned {date} at {time}") + ".png"
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url,
              let data = ImageFile.encode(image, format: .png, quality: 1, scale: CGFloat(image.width) / pointSize.width) else { return }
        try? data.write(to: url)
    }
    @objc func setOpacity(_ item: NSMenuItem) { alphaValue = CGFloat(item.tag) / 100 }
    @objc func actualSize() { setZoom(1) }
    @objc func closeAllPins() { PinWindow.closeAll() }
}

private final class PinView: NSView {
    let image: CGImage
    weak var owner: PinWindow?
    init(image: CGImage) { self.image = image; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.current?.cgContext.interpolationQuality = .high
        NSGraphicsContext.current?.cgContext.draw(image, in: bounds)
        NSColor.controlAccentColor.withAlphaComponent(0.6).setStroke()
        let p = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5))
        p.lineWidth = 1
        p.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { owner?.closePin(); return }
        window?.performDrag(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let owner else { return nil }
        let m = NSMenu()
        func item(_ t: String, _ s: Selector, _ key: String = "") -> NSMenuItem {
            let i = NSMenuItem(title: t, action: s, keyEquivalent: key); i.target = owner; return i
        }
        m.addItem(item(L("Copy"), #selector(PinWindow.copyImage), "c"))
        m.addItem(item(L("Save As…"), #selector(PinWindow.saveImage)))
        m.addItem(item(L("Actual Size"), #selector(PinWindow.actualSize), "0"))
        let opacity = NSMenuItem(title: L("Opacity"), action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for v in [100, 80, 60, 40, 20] {
            let i = item("\(v)%", #selector(PinWindow.setOpacity(_:)))
            i.tag = v
            i.state = Int((owner.alphaValue * 100).rounded()) == v ? .on : .off
            sub.addItem(i)
        }
        opacity.submenu = sub
        m.addItem(opacity)
        m.addItem(.separator())
        m.addItem(item(L("Close"), #selector(PinWindow.closePin), "w"))
        m.addItem(item(L("Close All Pinned"), #selector(PinWindow.closeAllPins)))
        return m
    }
}
