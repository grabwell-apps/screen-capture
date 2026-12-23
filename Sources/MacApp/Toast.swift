import AppKit
import SwiftUI

/// A small card in the bottom-right corner after a capture: thumbnail, what happened, and buttons. Unlike macOS's
/// own floating thumbnail it never holds anything back: the clipboard and the file are already done when it
/// appears. It goes away by itself (not while the pointer is on it); the thumbnail can be dragged into any app.
struct ToastContent {
    var image: NSImage?
    var symbol: String?
    var title: String
    var detail: String
    var file: URL?
    var isError = false
    var actions: [(String, () -> Void)] = []
}

enum Toast {
    private static var panel: NSPanel?
    private static var hideWork: DispatchWorkItem?
    static private(set) var lastShown: ToastContent?

    static func show(_ content: ToastContent, seconds: Double) {
        lastShown = content
        if System.selfTest { return System.record("toast \(content.title)") }
        hide()
        let view = ToastView(content: content, close: { hide() }, hovering: { inside in
            if inside { hideWork?.cancel() } else { scheduleHide(after: 2) }
        })
        let host = NSHostingView(rootView: view)
        host.frame.size = host.fittingSize
        let p = NSPanel(contentRect: CGRect(origin: .zero, size: host.fittingSize),
                        styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        p.contentView = host
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let vf = screen?.visibleFrame {
            p.setFrameOrigin(CGPoint(x: vf.maxX - p.frame.width - 16, y: vf.minY + 16))
        }
        p.orderFrontRegardless()
        panel = p
        scheduleHide(after: seconds)
    }

    private static func scheduleHide(after seconds: Double) {
        hideWork?.cancel()
        let w = DispatchWorkItem { hide() }
        hideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    static func hide() {
        hideWork?.cancel()
        panel?.orderOut(nil)
        panel = nil
    }
}

private struct ToastView: View {
    let content: ToastContent
    let close: () -> Void
    let hovering: (Bool) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if let image = content.image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: 120, maxHeight: 80)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))
                    .onDrag { content.file.flatMap { NSItemProvider(contentsOf: $0) } ?? NSItemProvider(object: image) }
                    .onTapGesture { if let f = content.file { System.open(f); close() } }
                    .help(content.file == nil ? "" : L("Click to open, or drag into another app"))
            } else if let symbol = content.symbol {
                Image(systemName: symbol)
                    .font(.system(size: 26))
                    .foregroundStyle(content.isError ? Color.orange : Color.accentColor)
                    .frame(width: 40)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(content.title).font(.headline)
                if !content.detail.isEmpty {
                    Text(content.detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !content.actions.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(Array(content.actions.enumerated()), id: \.offset) { _, a in
                            Button(a.0) { a.1(); close() }.controlSize(.small)
                        }
                    }.padding(.top, 2)
                }
            }
            .frame(width: 230, alignment: .leading)
            Button(action: close) { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                .buttonStyle(.borderless)
                .accessibilityLabel(L("Close"))
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.1)))
        .padding(1)
        .onHover(perform: hovering)
    }
}
