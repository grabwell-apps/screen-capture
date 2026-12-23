import AppKit
import CaptureCore
import SwiftUI
import WebKit

/// Capture Web Page: loads an address off screen at a chosen width and captures the whole page, top to bottom,
/// as one picture (then the usual after-capture steps: clipboard, file, preview).
final class WebCapture: NSObject, WKNavigationDelegate {
    private var webView: WKWebView?
    private var hostWindow: NSWindow?
    private var done: ((Result<CGImage, Error>) -> Void)?
    private var timeout: DispatchWorkItem?
    static let maxHeight: CGFloat = 16_000

    func capture(_ url: URL, width: CGFloat, done: @escaping (Result<CGImage, Error>) -> Void) {
        self.done = done
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: width, height: 900), configuration: config)
        web.navigationDelegate = self
        // A window far off screen: the page needs one to lay out and draw.
        let w = NSWindow(contentRect: CGRect(x: -30_000, y: -30_000, width: width, height: 900), styleMask: .borderless,
                         backing: .buffered, defer: false)
        w.contentView = web
        w.orderBack(nil)
        hostWindow = w
        webView = web
        if url.isFileURL { web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent()) }
        else { web.load(URLRequest(url: url, timeoutInterval: 30)) }
        let t = DispatchWorkItem { [weak self] in self?.fail(RecorderError.message(L("The page took too long to load."))) }
        timeout = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 40, execute: t)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // Give late images and fonts a moment, then size the view to the whole page and take the picture.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            webView.evaluateJavaScript("Math.max(document.body.scrollHeight, document.documentElement.scrollHeight)") { value, _ in
                let height = min(CGFloat((value as? NSNumber)?.doubleValue ?? 900), WebCapture.maxHeight)
                self.hostWindow?.setContentSize(CGSize(width: webView.frame.width, height: height))
                webView.frame = CGRect(x: 0, y: 0, width: webView.frame.width, height: height)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    let c = WKSnapshotConfiguration()
                    c.rect = webView.bounds
                    webView.takeSnapshot(with: c) { image, error in
                        if let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) { self.succeed(cg) }
                        else { self.fail(error ?? RecorderError.message(L("The page couldn't be drawn."))) }
                    }
                }
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(error) }

    private func succeed(_ image: CGImage) { finish(.success(image)) }
    private func fail(_ e: Error) { finish(.failure(e)) }

    private func finish(_ r: Result<CGImage, Error>) {
        timeout?.cancel()
        guard let done else { return }
        self.done = nil
        hostWindow?.orderOut(nil)
        hostWindow = nil
        webView = nil
        done(r)
    }
}

/// The small window that asks for the address and width.
final class WebCaptureWindow: ObservableObject {
    @Published var address = "https://"
    @Published var width = 1280
    @Published var busy = false
    private var window: NSWindow?
    private let capturer = WebCapture()
    var onImage: (CGImage, CGFloat, String) -> Void = { _, _, _ in }

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 460, height: 150), styleMask: [.titled, .closable],
                             backing: .buffered, defer: false)
            w.title = L("Capture Web Page")
            w.contentView = NSHostingView(rootView: WebCaptureView(state: self))
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func go() {
        var text = address.trimmingCharacters(in: .whitespaces)
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), url.host != nil else {
            Toast.show(ToastContent(symbol: "exclamationmark.triangle", title: L("That isn't a web address"), detail: address, isError: true), seconds: 5)
            return
        }
        busy = true
        capturer.capture(url, width: CGFloat(width)) { [weak self] r in
            guard let self else { return }
            busy = false
            switch r {
            case .success(let img):
                window?.orderOut(nil)
                onImage(img, CGFloat(img.width) / CGFloat(width), url.host ?? "Web")
            case .failure(let e):
                Toast.show(ToastContent(symbol: "exclamationmark.triangle", title: L("Couldn't capture the page"),
                                        detail: e.localizedDescription, isError: true), seconds: 8)
            }
        }
    }
}

private struct WebCaptureView: View {
    @ObservedObject var state: WebCaptureWindow
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField(L("Web address"), text: $state.address).textFieldStyle(.roundedBorder).onSubmit { state.go() }
            HStack {
                Picker(L("Width"), selection: $state.width) {
                    Text(L("Phone (390)")).tag(390)
                    Text(L("Tablet (820)")).tag(820)
                    Text(L("Laptop (1280)")).tag(1280)
                    Text(L("Desktop (1920)")).tag(1920)
                }.frame(maxWidth: 260)
                Spacer()
                if state.busy { ProgressView().controlSize(.small) }
                Button(L("Capture")) { state.go() }.keyboardShortcut(.defaultAction).disabled(state.busy)
            }
            Text(L("The whole page is captured, top to bottom (up to 16,000 points), in a private window with no cookies."))
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 460)
    }
}
