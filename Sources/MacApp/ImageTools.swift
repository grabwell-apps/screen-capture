import AppKit
import CaptureCore
import CoreImage
import SwiftUI
import UniformTypeIdentifiers
import Vision

/// The picture operations behind the QR Code and Image Tools windows.
enum ImageTools {
    static func context(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(data: nil, width: max(1, w), height: max(1, h), bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// Pictures side by side or one under another; `background` nil = transparent.
    static func combine(_ images: [CGImage], direction: Combine.Direction, align: Combine.Align, spacing: CGFloat, background: RGBA?) -> CGImage? {
        let (size, rects) = Combine.layout(images.map { CGSize(width: $0.width, height: $0.height) }, direction: direction, align: align, spacing: spacing)
        guard let ctx = context(Int(size.width), Int(size.height)) else { return nil }
        if let background { ctx.setFillColor(background.cgColor); ctx.fill(CGRect(origin: .zero, size: size)) }
        for (img, r) in zip(images, rects) {
            ctx.draw(img, in: CGRect(x: r.minX, y: size.height - r.maxY, width: r.width, height: r.height))
        }
        return ctx.makeImage()
    }

    /// Tiles in reading order (left to right, top to bottom).
    static func split(_ image: CGImage, rows: Int, columns: Int) -> [CGImage] {
        Combine.split(CGSize(width: image.width, height: image.height), rows: rows, columns: columns).compactMap { image.cropping(to: $0) }
    }

    static func resize(_ image: CGImage, to size: CGSize) -> CGImage { image.scaled(to: size) }

    /// The main subject kept, the background made transparent (macOS's own subject detection, on this Mac).
    static func removeBackground(_ image: CGImage) throws -> CGImage {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])
        guard let result = request.results?.first, !result.allInstances.isEmpty else {
            throw RecorderError.message(L("No clear subject was found in this picture."))
        }
        let buffer = try result.generateMaskedImage(ofInstances: result.allInstances, from: handler, croppedToInstancesExtent: false)
        let ci = CIImage(cvPixelBuffer: buffer)
        guard let out = CIContext().createCGImage(ci, from: ci.extent) else { throw CocoaError(.fileWriteUnknown) }
        return out
    }

    /// A QR code at about `pixels` wide, with sharp modules.
    static func qrCode(_ text: String, correction: String = "M", pixels: Int = 600, foreground: RGBA = .black, background: RGBA = .white) -> CGImage? {
        guard !text.isEmpty, let f = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        f.setValue(Data(text.utf8), forKey: "inputMessage")
        f.setValue(correction, forKey: "inputCorrectionLevel")
        guard var img = f.outputImage else { return nil }
        let colour = CIFilter(name: "CIFalseColor")!
        colour.setValue(img, forKey: kCIInputImageKey)
        colour.setValue(CIColor(cgColor: foreground.cgColor), forKey: "inputColor0")
        colour.setValue(CIColor(cgColor: background.cgColor), forKey: "inputColor1")
        img = colour.outputImage ?? img
        // Whole-number scaling keeps every module square and crisp, plus a quiet zone of 4 modules.
        let modules = img.extent.width
        let k = max(1, (CGFloat(pixels) / (modules + 8)).rounded(.down))
        img = img.transformed(by: CGAffineTransform(scaleX: k, y: k))
        let pad = 4 * k
        let full = img.composited(over: CIImage(color: CIColor(cgColor: background.cgColor)).cropped(to: img.extent.insetBy(dx: -pad, dy: -pad)))
        return CIContext().createCGImage(full, from: full.extent)
    }

    static func load(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    static func write(_ image: CGImage, to url: URL, format: ImageFormat, quality: Double = 0.9) throws {
        guard let data = ImageFile.encode(image, format: format, quality: quality, scale: 1) else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: url, options: .atomic)
    }
}

// MARK: - QR code window

final class QRWindowController: ObservableObject {
    enum Kind: String, CaseIterable { case text, wifi, email, phone, sms }
    @Published var kind = Kind.text
    @Published var text = ""
    @Published var ssid = ""
    @Published var password = ""
    @Published var security = "WPA"
    @Published var hidden = false
    @Published var to = ""
    @Published var subject = ""
    @Published var body = ""
    @Published var number = ""
    @Published var message = ""
    @Published var correction = "M"
    @Published var size = 600
    private var window: NSWindow?
    weak var app: AppController?

    var content: QRContent {
        switch kind {
        case .text: return .text(text)
        case .wifi: return .wifi(ssid: ssid, password: password, security: security, hidden: hidden)
        case .email: return .email(to: to, subject: subject, body: body)
        case .phone: return .phone(number)
        case .sms: return .sms(number: number, message: message)
        }
    }

    var image: CGImage? {
        let p = content.payload
        let empty: Bool
        switch kind {
        case .text: empty = text.isEmpty
        case .wifi: empty = ssid.isEmpty
        case .email: empty = to.isEmpty
        case .phone, .sms: empty = number.isEmpty
        }
        return empty ? nil : ImageTools.qrCode(p, correction: correction, pixels: size)
    }

    func show(prefill: String? = nil) {
        if let prefill, !prefill.isEmpty { kind = .text; text = prefill }
        if System.selfTest { return System.record("qr window") }
        if window == nil {
            let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 420), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = L("Make a QR Code")
            w.contentView = NSHostingView(rootView: QRView(state: self))
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func copy() {
        guard let img = image else { return }
        if Clipboard.copyImage(img) { Toast.show(ToastContent(image: NSImage(cgImage: img, size: .zero), title: L("QR code copied"), detail: ""), seconds: 3) }
    }

    func save() {
        guard let img = image, let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = L("QR code") + ".png"
        panel.beginSheetModal(for: window) { r in
            guard r == .OK, let url = panel.url else { return }
            try? ImageTools.write(img, to: url, format: .png)
        }
    }

    func pin() { if let img = image { PinWindow.pin(img, scale: 2) } }
}

struct QRView: View {
    @ObservedObject var state: QRWindowController
    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            Form {
                Picker(L("Contains"), selection: $state.kind) {
                    Text(L("Text or link")).tag(QRWindowController.Kind.text)
                    Text(L("Wi-Fi network")).tag(QRWindowController.Kind.wifi)
                    Text(L("E-mail")).tag(QRWindowController.Kind.email)
                    Text(L("Phone number")).tag(QRWindowController.Kind.phone)
                    Text(L("Text message")).tag(QRWindowController.Kind.sms)
                }
                switch state.kind {
                case .text:
                    TextField(L("Text or link"), text: $state.text, axis: .vertical).lineLimit(3...6)
                case .wifi:
                    TextField(L("Network name"), text: $state.ssid)
                    SecureField(L("Password"), text: $state.password)
                    Picker(L("Security"), selection: $state.security) {
                        Text("WPA/WPA2/WPA3").tag("WPA"); Text("WEP").tag("WEP"); Text(L("None")).tag("nopass")
                    }
                    Toggle(L("Hidden network"), isOn: $state.hidden)
                case .email:
                    TextField(L("To"), text: $state.to)
                    TextField(L("Subject"), text: $state.subject)
                    TextField(L("Message"), text: $state.body, axis: .vertical).lineLimit(2...4)
                case .phone:
                    TextField(L("Number"), text: $state.number)
                case .sms:
                    TextField(L("Number"), text: $state.number)
                    TextField(L("Message"), text: $state.message)
                }
                Picker(L("Error correction"), selection: $state.correction) {
                    Text(L("Low (7 %)")).tag("L"); Text(L("Medium (15 %)")).tag("M"); Text(L("High (25 %)")).tag("Q"); Text(L("Highest (30 %)")).tag("H")
                }
                Picker(L("Size"), selection: $state.size) {
                    ForEach([300, 600, 1000, 2000], id: \.self) { Text("\($0) px").tag($0) }
                }
            }
            .formStyle(.grouped)
            .frame(width: 340)
            VStack(spacing: 12) {
                Group {
                    if let img = state.image {
                        Image(nsImage: NSImage(cgImage: img, size: .zero)).resizable().interpolation(.none).scaledToFit()
                    } else {
                        RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [5]))
                            .overlay(Text(L("Type something to make a code")).foregroundStyle(.secondary).multilineTextAlignment(.center).padding())
                    }
                }
                .frame(width: 220, height: 220)
                HStack {
                    Button(L("Copy")) { state.copy() }.keyboardShortcut(.defaultAction)
                    Button(L("Save…")) { state.save() }
                    Button(L("Pin")) { state.pin() }
                }.disabled(state.image == nil)
            }
        }
        .padding(20)
    }
}

// MARK: - Image Tools window

final class ImageToolsWindowController: ObservableObject {
    enum Tool: String, CaseIterable { case combine, split, resize, removeBackground }
    struct Item: Identifiable { let id = UUID(); let name: String; let url: URL?; let image: CGImage }

    @Published var tool = Tool.combine
    @Published var items: [Item] = []
    @Published var direction = Combine.Direction.vertical
    @Published var align = Combine.Align.centre
    @Published var spacing = 16.0
    @Published var transparent = false
    @Published var background = Color.white
    @Published var rows = 2
    @Published var columns = 2
    @Published var byPercent = false
    @Published var maxSide = 1600.0
    @Published var percent = 50.0
    @Published var format = ImageFormat.png
    @Published var busy = false
    private var window: NSWindow?
    weak var app: AppController?

    func show() {
        if System.selfTest { return System.record("image tools window") }
        if window == nil {
            let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            w.title = L("Image Tools")
            w.contentView = NSHostingView(rootView: ImageToolsView(state: self))
            w.contentMinSize = CGSize(width: 600, height: 440)
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func add(_ urls: [URL]) {
        for u in urls { if let img = ImageTools.load(u) { items.append(Item(name: u.lastPathComponent, url: u, image: img)) } }
    }

    func addFiles() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]
        p.allowsMultipleSelection = true
        guard p.runModal() == .OK else { return }
        add(p.urls)
    }

    func addClipboard() {
        guard let img = app?.clipboardImage() else { return }
        items.append(Item(name: L("Clipboard picture"), url: nil, image: img))
    }

    func addLastScreenshot() {
        guard let f = app?.history.lastScreenshot?.fileURL else { return }
        add([f])
    }

    private func fail(_ message: String) {
        System.play(.failed)
        Toast.show(ToastContent(symbol: "exclamationmark.triangle", title: L("Image Tools"), detail: message, isError: true), seconds: 8)
    }

    // MARK: Running

    var combined: CGImage? {
        let bg: RGBA? = transparent ? nil : RGBA(NSColor(background))
        return ImageTools.combine(items.map(\.image), direction: direction, align: align, spacing: spacing, background: bg)
    }

    /// Copies or opens the combined picture.
    func combineCopy() { if let img = combined, Clipboard.copyImage(img) { Toast.show(ToastContent(image: NSImage(cgImage: img, size: .zero), title: L("Combined picture copied"), detail: "\(img.width) × \(img.height)"), seconds: 4) } }
    func combineEdit() { if let img = combined { EditorWindowController.open(image: img, scale: 1, source: nil, app: app) } }

    /// Where results go: next to the first original, or the screenshots folder.
    private func outputFolder(_ item: Item?) -> URL {
        item?.url?.deletingLastPathComponent() ?? expandedFolder(app?.model.settings.screenshotFolder ?? "~/Pictures")
    }

    @discardableResult
    func splitAll() -> [URL] {
        var out: [URL] = []
        for item in items {
            let folder = outputFolder(item)
            let base = (item.name as NSString).deletingPathExtension
            for (i, tile) in ImageTools.split(item.image, rows: rows, columns: columns).enumerated() {
                let r = i / max(1, columns) + 1, c = i % max(1, columns) + 1
                let url = FileNaming.uniqueURL(folder: folder, name: "\(base) r\(r)c\(c)", ext: "png")
                do { try ImageTools.write(tile, to: url, format: .png); out.append(url) } catch { fail(error.localizedDescription); return out }
            }
        }
        done(out, L("Split into %d pictures"))
        return out
    }

    @discardableResult
    func resizeAll() -> [URL] {
        var out: [URL] = []
        for item in items {
            let size = Combine.resized(CGSize(width: item.image.width, height: item.image.height),
                                       maxSide: byPercent ? nil : CGFloat(maxSide), percent: byPercent ? CGFloat(percent) : nil)
            let img = ImageTools.resize(item.image, to: size)
            let url = FileNaming.uniqueURL(folder: outputFolder(item), name: (item.name as NSString).deletingPathExtension + " (\(Int(size.width))×\(Int(size.height)))",
                                           ext: format.fileExtension)
            do { try ImageTools.write(img, to: url, format: format); out.append(url) } catch { fail(error.localizedDescription); return out }
        }
        done(out, L("Saved %d resized pictures"))
        return out
    }

    func removeBackgrounds(wait: Bool = false, finished: (([URL]) -> Void)? = nil) {
        busy = true
        let list = items
        let job = {
            var out: [URL] = [], errors: [String] = []
            for item in list {
                do {
                    let img = try ImageTools.removeBackground(item.image)
                    let url = FileNaming.uniqueURL(folder: self.outputFolder(item), name: (item.name as NSString).deletingPathExtension + L(" (no background)"), ext: "png")
                    try ImageTools.write(img, to: url, format: .png)
                    out.append(url)
                } catch { errors.append("\(item.name): \(error.localizedDescription)") }
            }
            let report = {
                self.busy = false
                if !errors.isEmpty { self.fail(errors.joined(separator: "\n")) }
                if !out.isEmpty { self.done(out, L("Saved %d pictures without their background")) }
                finished?(out)
            }
            if wait { report() } else { DispatchQueue.main.async(execute: report) }
        }
        if wait { job() } else { DispatchQueue.global(qos: .userInitiated).async(execute: job) }
    }

    private func done(_ urls: [URL], _ format: String) {
        guard let first = urls.first else { return }
        Toast.show(ToastContent(symbol: "checkmark.circle", title: String(format: format, urls.count), detail: first.deletingLastPathComponent().path,
                                file: first, actions: [(L("Show in Finder"), { System.reveal(first) })]), seconds: 6)
    }
}

struct ImageToolsView: View {
    @ObservedObject var state: ImageToolsWindowController
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("", selection: $state.tool) {
                Text(L("Combine")).tag(ImageToolsWindowController.Tool.combine)
                Text(L("Split")).tag(ImageToolsWindowController.Tool.split)
                Text(L("Resize & Convert")).tag(ImageToolsWindowController.Tool.resize)
                Text(L("Remove Background")).tag(ImageToolsWindowController.Tool.removeBackground)
            }.pickerStyle(.segmented).labelsHidden()
            HStack(alignment: .top, spacing: 16) {
                files
                VStack(alignment: .leading, spacing: 10) { options; Spacer() }.frame(width: 250)
            }
        }
        .padding(16)
    }

    private var files: some View {
        VStack(alignment: .leading, spacing: 8) {
            List {
                ForEach(state.items) { item in
                    HStack {
                        Image(nsImage: NSImage(cgImage: item.image, size: .zero)).resizable().scaledToFit().frame(width: 40, height: 30)
                        Text(item.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text("\(item.image.width)×\(item.image.height)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .onMove { state.items.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { state.items.remove(atOffsets: $0) }
            }
            .overlay {
                if state.items.isEmpty {
                    Text(L("Drop pictures here")).foregroundStyle(.secondary)
                }
            }
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                for p in providers {
                    _ = p.loadObject(ofClass: URL.self) { url, _ in if let url { DispatchQueue.main.async { state.add([url]) } } }
                }
                return true
            }
            HStack {
                Menu(L("Add")) {
                    Button(L("Files…")) { state.addFiles() }
                    Button(L("The Clipboard's Picture")) { state.addClipboard() }
                    Button(L("The Last Screenshot")) { state.addLastScreenshot() }
                }.fixedSize()
                Text(L("or drop pictures in the list; drag to reorder")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(L("Clear")) { state.items.removeAll() }.disabled(state.items.isEmpty)
            }
        }
    }

    @ViewBuilder private var options: some View {
        switch state.tool {
        case .combine:
            Picker(L("Direction"), selection: $state.direction) {
                Text(L("Side by side")).tag(Combine.Direction.horizontal); Text(L("One under another")).tag(Combine.Direction.vertical)
            }
            Picker(L("Line up"), selection: $state.align) {
                Text(L("Start")).tag(Combine.Align.start); Text(L("Centre")).tag(Combine.Align.centre); Text(L("End")).tag(Combine.Align.end)
            }
            HStack { Text(L("Space")); Slider(value: $state.spacing, in: 0...100); Text("\(Int(state.spacing)) px").monospacedDigit() }
            Toggle(L("Transparent background"), isOn: $state.transparent)
            if !state.transparent { ColorPicker(L("Background"), selection: $state.background) }
            HStack {
                Button(L("Copy")) { state.combineCopy() }.keyboardShortcut(.defaultAction)
                Button(L("Open in Editor")) { state.combineEdit() }
            }.disabled(state.items.count < 2)
        case .split:
            Stepper(String(format: L("%d rows"), state.rows), value: $state.rows, in: 1...20)
            Stepper(String(format: L("%d columns"), state.columns), value: $state.columns, in: 1...20)
            Text(L("Tiles are saved as PNG files next to each picture.")).font(.caption).foregroundStyle(.secondary)
            Button(L("Split")) { state.splitAll() }.disabled(state.items.isEmpty)
        case .resize:
            Picker("", selection: $state.byPercent) {
                Text(L("Longest side")).tag(false); Text(L("Percent")).tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            if state.byPercent {
                HStack { Slider(value: $state.percent, in: 5...200, step: 5); Text("\(Int(state.percent)) %").monospacedDigit() }
            } else {
                HStack { Text(L("At most")); TextField("", value: $state.maxSide, format: .number).frame(width: 70); Text("px") }
            }
            Picker(L("Format"), selection: $state.format) { ForEach(ImageFormat.allCases, id: \.self) { Text($0.title).tag($0) } }
            Text(L("Saved next to each original; the originals are kept.")).font(.caption).foregroundStyle(.secondary)
            Button(L("Resize")) { state.resizeAll() }.disabled(state.items.isEmpty)
        case .removeBackground:
            Text(L("Keeps the main subject (a person, product or window) and makes the rest transparent. Done on this Mac.")).font(.callout)
            HStack {
                Button(L("Remove Background")) { state.removeBackgrounds() }.disabled(state.items.isEmpty || state.busy)
                if state.busy { ProgressView().controlSize(.small) }
            }
        }
    }
}
