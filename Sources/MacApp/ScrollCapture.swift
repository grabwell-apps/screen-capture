import AppKit
import CaptureCore
import SwiftUI

/// Scrolling capture: the user scrolls the chosen area slowly; it's captured a few times a second and joined into
/// one tall picture. A small panel under the area shows progress, with Done and Cancel. The panel doesn't take
/// focus, so scrolling keeps going to the app underneath.
final class ScrollCapture: ObservableObject {
    @Published var height = 0
    @Published var frames = 0
    @Published var lost = false
    private var stitcher = Stitcher()
    private var images: [Int: CGImage] = [:]
    private var timer: Timer?
    private var panel: NSPanel?
    private let frame = RecordingFrame()
    private let selection: Selection
    private let pointer: Bool
    private var busy = false
    private let done: (CGImage?) -> Void
    /// Taller pictures are stopped here (about 40 screens).
    static let maxHeight = 40_000

    init(selection: Selection, pointer: Bool, done: @escaping (CGImage?) -> Void) {
        self.selection = selection
        self.pointer = pointer
        self.done = done
    }

    func start() {
        frame.show(around: selection.global)
        let host = NSHostingView(rootView: ScrollPanelView(state: self, finish: { [weak self] in self?.finish() },
                                                           cancel: { [weak self] in self?.cancel() }))
        host.frame.size = host.fittingSize
        let p = NSPanel(contentRect: CGRect(origin: .zero, size: host.fittingSize), styleMask: [.nonactivatingPanel, .borderless],
                        backing: .buffered, defer: false)
        p.contentView = host
        p.isOpaque = false
        p.backgroundColor = .clear
        p.level = .statusBar
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let g = selection.global, vf = selection.frozen.screen.visibleFrame
        var origin = CGPoint(x: g.midX - p.frame.width / 2, y: g.minY - p.frame.height - 12)
        if origin.y < vf.minY { origin.y = min(g.maxY + 12, vf.maxY - p.frame.height) }
        if origin.y < vf.minY { origin.y = g.minY + 12 }
        origin.x = min(max(vf.minX + 8, origin.x), vf.maxX - p.frame.width - 8)
        p.setFrameOrigin(origin)
        p.orderFrontRegardless()
        panel = p
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in self?.tick() }
        tick()
    }

    private func tick() {
        guard !busy else { return }
        busy = true
        let sel = selection
        Task { @MainActor in
            defer { busy = false }
            guard let img = try? await ScreenGrab.captureLive(displayID: sel.frozen.displayID, area: sel.displayTopLeft,
                                                               scale: sel.frozen.scale, options: .init(pointer: pointer)) else { return }
            let index = frames
            switch stitcher.add(ScrollCapture.rowSignatures(img)) {
            case .first, .added:
                images[index] = img
                lost = false
            case .noMatch:
                lost = true
            case .unchanged:
                break
            }
            frames += 1
            height = stitcher.rows.count
            if height >= ScrollCapture.maxHeight { finish() }
        }
    }

    func finish() {
        stop()
        done(compose())
    }

    func cancel() {
        stop()
        done(nil)
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
        panel = nil
        frame.hide()
    }

    /// Draws the joined picture: consecutive rows from the same frame are copied as one band.
    private func compose() -> CGImage? {
        let sources = stitcher.sources
        guard let first = images[0], !sources.isEmpty else { return nil }
        let w = first.width, h = sources.count
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: first.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        var i = 0
        while i < sources.count {
            let (f, r) = sources[i]
            var n = 1
            while i + n < sources.count, sources[i + n].frame == f, sources[i + n].row == r + n { n += 1 }
            if let img = images[f], let band = img.cropping(to: CGRect(x: 0, y: r, width: w, height: n)) {
                // Output row i is i rows from the top; CGContext counts from the bottom.
                ctx.draw(band, in: CGRect(x: 0, y: h - i - n, width: w, height: n))
            }
            i += n
        }
        return ctx.makeImage()
    }

    /// One number per pixel row, from every fourth pixel, leaving out the right edge where macOS draws scroll bars
    /// while scrolling.
    static func rowSignatures(_ image: CGImage) -> [UInt64] {
        let w = image.width, h = image.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return [] }
        let bytes = data.assumingMemoryBound(to: UInt32.self)
        let usable = max(1, w - min(w / 5, 40))
        var out = [UInt64](repeating: 0, count: h)
        for y in 0..<h {
            var hash: UInt64 = 0xcbf2_9ce4_8422_2325
            let row = bytes + y * w
            var x = 0
            while x < usable {
                hash = (hash ^ UInt64(row[x] & 0xF0F0_F0F0)) &* 0x100_0000_01b3   // low bits ignored: tiny colour noise
                x += 4
            }
            out[y] = hash
        }
        return out
    }
}

private struct ScrollPanelView: View {
    @ObservedObject var state: ScrollCapture
    let finish: () -> Void
    let cancel: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.up.and.down.text.horizontal").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(state.frames <= 1 ? L("Scroll down slowly…") : String(format: L("%d pixels tall"), state.height)).font(.headline)
                Text(state.lost ? L("Lost track: scroll back up a little, then more slowly.") : L("Click Done when you reach the end."))
                    .font(.caption).foregroundStyle(state.lost ? .orange : .secondary)
            }
            .frame(width: 230, alignment: .leading)
            Button(L("Done"), action: finish).keyboardShortcut(.defaultAction)
            Button(L("Cancel"), action: cancel)
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}
