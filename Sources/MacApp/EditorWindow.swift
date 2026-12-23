import AppKit
import CaptureCore
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// Grabwell Capture's editable copy (picture plus marks).
    static let gwcapture = UTType(filenameExtension: EditorProject.fileExtension, conformingTo: .json) ?? .json
}

/// One editor window. Several can be open at once (one per picture).
final class EditorWindowController: NSObject, NSWindowDelegate {
    private static var open: [EditorWindowController] = []
    static var count: Int { open.count }

    let model: EditorModel
    let canvas: EditorCanvas
    private(set) var window: NSWindow?
    private(set) weak var app: AppController?
    /// When set, Done hands the finished picture on (to the usual after-capture steps) instead of saving it here.
    private let handOn: ((CGImage, CGFloat) -> Void)?
    private var scrollView: NSScrollView?

    init(model: EditorModel, app: AppController?, handOn: ((CGImage, CGFloat) -> Void)?) {
        self.model = model
        self.app = app
        self.handOn = handOn
        canvas = EditorCanvas(model: model)
        super.init()
        canvas.onDone = { [weak self] in self?.done() }
        canvas.onClose = { [weak self] in self?.window?.performClose(nil) }
        model.onBackdropChange = { [weak app] b in app?.model.settings.backdrop = b }
    }

    // MARK: Opening

    @discardableResult
    static func open(image: CGImage, scale: CGFloat, source: URL?, app: AppController?,
                     handOn: ((CGImage, CGFloat) -> Void)? = nil, document: EditorDocument? = nil) -> EditorWindowController {
        let m = EditorModel(image: image, scale: scale, source: source, document: document)
        // A new picture starts with the last background used (on or off), like the apps compared.
        if document == nil, let b = app?.model.settings.backdrop { m.doc.backdrop = b; m.markSaved() }
        let c = EditorWindowController(model: m, app: app, handOn: handOn)
        open.append(c)
        c.show()
        return c
    }

    /// Opens a picture file or an editable copy.
    @discardableResult
    static func open(file url: URL, app: AppController?) -> EditorWindowController? {
        if url.pathExtension.lowercased() == EditorProject.fileExtension {
            guard let data = try? Data(contentsOf: url), let p = try? EditorProject.decode(data),
                  let src = CGImageSourceCreateWithData(p.picture as CFData, nil),
                  let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                fail(L("That editable copy couldn't be opened."), url)
                return nil
            }
            return open(image: img, scale: CGFloat(p.document.scale), source: url, app: app, document: p.document)
        }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
            fail(L("That file isn't a picture this Mac can read."), url)
            return nil
        }
        return open(image: img, scale: imageScale(src, img), source: url, app: app)
    }

    /// Retina captures are saved at 144 dpi: show them at their real size.
    static func imageScale(_ src: CGImageSource, _ img: CGImage) -> CGFloat {
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let dpi = (props?[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 72
        return max(1, min(4, (dpi / 72).rounded()))
    }

    private static func fail(_ message: String, _ url: URL) {
        System.play(.failed)
        Toast.show(ToastContent(symbol: "exclamationmark.triangle", title: L("Couldn't open it in the editor"),
                                detail: message + "\n" + url.lastPathComponent, isError: true), seconds: 8)
    }

    func show() {
        if System.selfTest { return System.record("editor window \(model.renderer.base.width)x\(model.renderer.base.height)") }
        let size = model.doc.size
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let vf = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        // Big enough for the picture at 100 % (plus the bars), never bigger than most of the screen.
        let chrome = CGSize(width: 40, height: 150)
        let w = min(max(760, size.width + chrome.width), vf.width * 0.9)
        let h = min(max(480, size.height + chrome.height), vf.height * 0.9)
        let win = NSWindow(contentRect: CGRect(x: 0, y: 0, width: w, height: h),
                           styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        win.title = model.source.map { String(format: L("Edit %@"), $0.lastPathComponent) } ?? L("Edit Screenshot")
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.contentMinSize = CGSize(width: 760, height: 420)
        win.contentView = NSHostingView(rootView: EditorView(model: model, controller: self))
        win.setFrameOrigin(CGPoint(x: vf.midX - w / 2 + CGFloat(Self.open.count - 1) * 24, y: vf.midY - h / 2 - CGFloat(Self.open.count - 1) * 24))
        window = win
        NSApp.activate()
        win.makeKeyAndOrderFront(nil)
        win.makeFirstResponder(canvas)
        DispatchQueue.main.async { self.zoomToFit(onlyShrink: true) }
    }

    func attach(_ sv: NSScrollView) {
        scrollView = sv
        model.objectWillChange.send()
    }

    // MARK: Zoom

    var zoom: CGFloat { scrollView?.magnification ?? 1 }

    func setZoom(_ z: CGFloat) {
        guard let sv = scrollView else { return }
        sv.magnification = min(sv.maxMagnification, max(sv.minMagnification, z))
        model.objectWillChange.send()
    }

    func zoomToFit(onlyShrink: Bool = false) {
        guard let sv = scrollView else { return }
        let avail = sv.contentSize, size = canvas.frame.size
        var z = min((avail.width - 24) / size.width, (avail.height - 24) / size.height)
        if onlyShrink { z = min(1, z) }
        setZoom(z)
    }

    // MARK: Output

    private func finished() -> CGImage? {
        canvas.endTextEditing()
        guard let img = model.flattened else {
            System.play(.failed)
            Toast.show(ToastContent(symbol: "exclamationmark.triangle", title: L("Couldn't draw the picture"), detail: "", isError: true), seconds: 6)
            return nil
        }
        return img
    }

    func copyPicture() {
        guard let img = finished() else { return }
        if Clipboard.copyImage(img) {
            Toast.show(ToastContent(image: NSImage(cgImage: img, size: .zero), title: L("Copied to the clipboard"),
                                    detail: "\(img.width) × \(img.height)"), seconds: 3)
        } else {
            System.play(.failed)
            Toast.show(ToastContent(symbol: "exclamationmark.triangle", title: L("The clipboard didn't take the picture"), detail: L("Try again."), isError: true), seconds: 6)
        }
    }

    /// Grab Text from the picture as it stands (or only from the crop being drawn).
    func grabText() {
        guard let img = finished(), let app else { return }
        app.textGrab.handle(img)
    }

    /// Opens the finished picture in another app (Open With).
    func openWith(_ appURL: URL) {
        guard let img = finished(), let data = ImageFile.encode(img, format: .png, quality: 1, scale: model.scale) else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(
            (model.source?.deletingPathExtension().lastPathComponent ?? L("Screenshot")) + " (edited).png")
        guard (try? data.write(to: url, options: .atomic)) != nil else { return }
        System.open([url], with: appURL)
    }

    func pin() {
        guard let img = finished() else { return }
        PinWindow.pin(img, scale: model.scale)
    }

    func share(from view: NSView?) {
        guard let img = finished(), let data = ImageFile.encode(img, format: .png, quality: 1, scale: model.scale) else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(
            (model.source?.deletingPathExtension().lastPathComponent ?? L("Screenshot")) + ".png")
        guard (try? data.write(to: url)) != nil else { return }
        guard let view = view ?? window?.contentView else { return }
        NSSharingServicePicker(items: [url]).show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    /// Done: with a capture waiting, hands the finished picture on to the usual steps (copy, save, preview);
    /// otherwise copies it and saves it over the picture it came from (or as a new file).
    func done() {
        guard let img = finished() else { return }
        if let handOn {
            handOn(img, model.scale)
            model.markSaved()
            close()
            return
        }
        let copied = Clipboard.copyImage(img)
        guard let url = save(img, to: model.source.flatMap { $0.pathExtension.lowercased() == EditorProject.fileExtension ? nil : $0 }) else { return }
        model.source = url
        model.markSaved()
        Toast.show(ToastContent(image: NSImage(cgImage: img, size: .zero), title: copied ? L("Copied and saved") : L("Saved"),
                                detail: url.lastPathComponent, file: url, actions: [(L("Show in Finder"), { System.reveal(url) })]), seconds: 5)
        close()
    }

    /// Writes the finished picture: over `target` in its own format, or as a new file in the screenshots folder.
    @discardableResult
    func save(_ img: CGImage, to target: URL?) -> URL? {
        let s = app?.model.settings ?? Settings()
        let url: URL
        let format: ImageFormat
        if let target {
            url = target
            format = ImageFormat.from(extension: target.pathExtension) ?? .png
        } else {
            let folder = expandedFolder(s.screenshotFolder)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            url = FileNaming.uniqueURL(folder: folder, name: FileNaming.name(pattern: s.screenshotName, app: L("Editor")), ext: s.imageFormat.fileExtension)
            format = s.imageFormat
        }
        do {
            guard let data = ImageFile.encode(img, format: format, quality: s.jpegQuality, scale: model.scale) else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: url, options: .atomic)
        } catch {
            System.play(.failed)
            Toast.show(ToastContent(symbol: "exclamationmark.triangle", title: L("Couldn't save the picture"),
                                    detail: "\(url.path): \(error.localizedDescription)", isError: true), seconds: 10)
            return nil
        }
        if target != nil { app?.history.refreshThumbnail(forFile: url, image: img) } else { app?.history.addScreenshot(img, file: url, app: L("Editor")) }
        return url
    }

    /// Save As: a picture (PNG, JPEG, HEIC) or an editable copy that keeps every mark changeable.
    func saveAs() {
        guard let window, let img = finished() else { return }
        let panel = NSSavePanel()
        let types: [(String, UTType)] = [("PNG", .png), ("JPEG", .jpeg), ("HEIC", .heic), (L("Editable copy (Grabwell Capture)"), .gwcapture)]
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.addItems(withTitles: types.map(\.0))
        let box = NSStackView(views: [NSTextField(labelWithString: L("Format:")), popup])
        box.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        panel.accessoryView = box
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = (model.source?.deletingPathExtension().lastPathComponent ?? L("Screenshot")) + ".png"
        panel.directoryURL = model.source?.deletingLastPathComponent() ?? expandedFolder(app?.model.settings.screenshotFolder ?? "~/Pictures")
        let target = PopupTarget { [weak panel] i in
            panel?.allowedContentTypes = [types[i].1]
            if let ext = types[i].1.preferredFilenameExtension, let name = panel?.nameFieldStringValue {
                panel?.nameFieldStringValue = (name as NSString).deletingPathExtension + "." + ext
            }
        }
        popup.target = target
        popup.action = #selector(PopupTarget.changed(_:))
        panel.beginSheetModal(for: window) { [self] r in
            _ = target
            guard r == .OK, let url = panel.url else { return }
            if url.pathExtension.lowercased() == EditorProject.fileExtension {
                if model.doc.hasRedactions, !System.selfTest {
                    let alert = NSAlert()
                    alert.messageText = L("The hidden parts can be uncovered in an editable copy")
                    alert.informativeText = L("An editable copy keeps the original picture, so anyone with the file can remove the blur, pixelate or redact marks. To share it with the hidden parts gone for good, save it as a picture (PNG, JPEG or HEIC).")
                    alert.addButton(withTitle: L("Save Editable Copy"))
                    alert.addButton(withTitle: L("Cancel"))
                    guard alert.runModal() == .alertFirstButtonReturn else { return }
                }
                do {
                    try model.projectData().write(to: url, options: .atomic)
                    model.source = url
                    model.markSaved()
                } catch {
                    System.play(.failed)
                    Toast.show(ToastContent(symbol: "exclamationmark.triangle", title: L("Couldn't save the editable copy"),
                                            detail: error.localizedDescription, isError: true), seconds: 8)
                }
            } else if save(img, to: url) != nil {
                model.source = url
                model.markSaved()
                window.title = String(format: L("Edit %@"), url.lastPathComponent)
            }
        }
    }

    // MARK: Closing

    func close() {
        window?.orderOut(nil)
        window?.delegate = nil
        Self.open.removeAll { $0 === self }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        canvas.endTextEditing()
        guard model.dirty else { close(); return false }
        let alert = NSAlert()
        alert.messageText = L("Keep your changes to this picture?")
        alert.informativeText = handOn != nil ? L("Done copies and saves it as usual. Discard throws the capture away.")
                                              : L("Done copies it and saves it. Discard closes without saving.")
        alert.addButton(withTitle: L("Done"))
        alert.addButton(withTitle: L("Discard"))
        alert.addButton(withTitle: L("Cancel"))
        alert.beginSheetModal(for: sender) { [self] r in
            switch r {
            case .alertFirstButtonReturn: done()
            case .alertSecondButtonReturn: close()
            default: break
            }
        }
        return false
    }

    /// The editor's ⌘ keys (the app has no menu bar of its own).
    func keyEquivalent(_ e: NSEvent) -> Bool {
        guard !canvas.isEditingText else { return false }
        let f = e.modifierFlags.intersection([.command, .shift, .option, .control])
        let c = e.charactersIgnoringModifiers?.lowercased() ?? ""
        switch (f, c) {
        case ([.command], "z"): model.undo()
        case ([.command, .shift], "z"), ([.command], "y"): model.redo()
        case ([.command], "c"): copyPicture()
        case ([.command], "s"): done()
        case ([.command, .shift], "s"): saveAs()
        case ([.command], "d"): model.duplicateSelected()
        case ([.command], "["): model.rotate(clockwise: false)
        case ([.command], "]"): model.rotate(clockwise: true)
        case ([.command], "p"): pin()
        case ([.command], "w"): window?.performClose(nil)
        case ([.command], "="), ([.command], "+"), ([.command, .shift], "="): setZoom(zoom * 1.25)
        case ([.command], "-"): setZoom(zoom / 1.25)
        case ([.command], "0"): setZoom(1)
        case ([.command], "9"): zoomToFit()
        case ([.command], "a"): model.tool = .select; model.selected = model.doc.annotations.last?.id
        default: return false
        }
        return true
    }
}

private final class PopupTarget: NSObject {
    let onChange: (Int) -> Void
    init(_ f: @escaping (Int) -> Void) { onChange = f }
    @objc func changed(_ sender: NSPopUpButton) { onChange(sender.indexOfSelectedItem) }
}

extension ImageFormat {
    static func from(extension ext: String) -> ImageFormat? {
        switch ext.lowercased() {
        case "png": return .png
        case "jpg", "jpeg": return .jpeg
        case "heic": return .heic
        default: return nil
        }
    }
}

// MARK: - The window's content

/// A scroll view that sends the editor's ⌘ keys to the controller.
private final class EditorScrollView: NSScrollView {
    weak var controller: EditorWindowController?
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if controller?.keyEquivalent(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
    override func magnify(with event: NSEvent) {
        super.magnify(with: event)
        controller?.model.objectWillChange.send()
    }
}

private struct CanvasHost: NSViewRepresentable {
    let controller: EditorWindowController

    func makeNSView(context: Context) -> NSScrollView {
        let sv = EditorScrollView()
        sv.controller = controller
        sv.contentView = CenteringClipView()
        sv.documentView = controller.canvas
        sv.hasVerticalScroller = true
        sv.hasHorizontalScroller = true
        sv.autohidesScrollers = true
        sv.allowsMagnification = true
        sv.minMagnification = 0.05
        sv.maxMagnification = 16
        sv.backgroundColor = NSColor(white: 0.5, alpha: 0.18)
        sv.drawsBackground = true
        controller.attach(sv)
        return sv
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {}
}

struct EditorView: View {
    @ObservedObject var model: EditorModel
    let controller: EditorWindowController

    var body: some View {
        VStack(spacing: 0) {
            ToolBar(model: model, controller: controller)
            Divider()
            StyleBar(model: model)
            Divider()
            HStack(spacing: 0) {
                CanvasHost(controller: controller).frame(minWidth: 300, minHeight: 200)
                if model.showBeautify {
                    Divider()
                    BeautifyPanel(model: model, controller: controller).frame(width: 260)
                }
            }
            Divider()
            FinishBar(model: model, controller: controller)
        }
    }
}

private let toolGroups: [[EditorTool]] = [
    [.select, .crop],
    [.arrow, .rectangle, .ellipse, .line, .pen, .highlighter],
    [.text, .counter],
    [.blur, .pixelate, .redact, .spotlight, .magnifier],
]

private func symbol(_ t: EditorTool) -> String {
    switch t {
    case .select: return "cursorarrow"
    case .rectangle: return "rectangle"
    case .ellipse: return "circle"
    case .line: return "line.diagonal"
    case .arrow: return "arrow.up.right"
    case .pen: return "pencil.tip"
    case .highlighter: return "highlighter"
    case .text: return "textformat"
    case .counter: return "1.circle"
    case .blur: return "drop"
    case .pixelate: return "checkerboard.rectangle"
    case .redact: return "rectangle.fill"
    case .spotlight: return "flashlight.on.fill"
    case .magnifier: return "plus.magnifyingglass"
    case .crop: return "crop"
    }
}

private struct ToolBar: View {
    @ObservedObject var model: EditorModel
    let controller: EditorWindowController

    private func hideSensitive() {
        let s = controller.app?.model.settings ?? Settings()
        model.hideSensitive(kinds: Set(s.redactKinds), words: [], style: s.redactStyle) { found in
            guard let found else {
                return Toast.show(ToastContent(symbol: "exclamationmark.triangle", title: L("Couldn't read the text in the picture"),
                                               detail: L("Nothing was covered. Cover things by hand with Blur, Pixelate or Redact."), isError: true), seconds: 6)
            }
            Toast.show(ToastContent(symbol: "eye.slash", title: found.isEmpty ? L("No sensitive information found") : L("Covered"),
                                    detail: found.isEmpty ? L("Check the picture yourself before sharing it.") : Redaction.summary(found)), seconds: 5)
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            ForEach(Array(toolGroups.enumerated()), id: \.offset) { i, group in
                if i > 0 { Divider().frame(height: 22) }
                HStack(spacing: 2) {
                    ForEach(group, id: \.self) { t in
                        Button { model.tool = t } label: {
                            Image(systemName: symbol(t)).frame(width: 26, height: 22)
                        }
                        .buttonStyle(.borderless)
                        .background(RoundedRectangle(cornerRadius: 5).fill(model.tool == t ? Color.accentColor.opacity(0.25) : .clear))
                        .help("\(L(t.title)) (\(String(t.key).uppercased()))")
                        .accessibilityLabel(L(t.title))
                    }
                }
            }
            Divider().frame(height: 22)
            Button { model.rotate(clockwise: false) } label: { Image(systemName: "rotate.left") }
                .buttonStyle(.borderless).help(L("Rotate Left (⌘[)"))
            Button { model.rotate(clockwise: true) } label: { Image(systemName: "rotate.right") }
                .buttonStyle(.borderless).help(L("Rotate Right (⌘])"))
            Menu {
                Button(L("Flip Horizontally")) { model.flip(horizontally: true) }
                Button(L("Flip Vertically")) { model.flip(horizontally: false) }
            } label: { Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right") }
                .menuStyle(.borderlessButton).fixedSize().help(L("Flip"))
            Divider().frame(height: 22)
            Button { controller.grabText() } label: { Image(systemName: "text.viewfinder") }
                .buttonStyle(.borderless).help(L("Grab Text: copy the words in this picture"))
            if let apps = controller.app?.model.settings.openWithApps, !apps.isEmpty {
                Menu {
                    ForEach(apps, id: \.self) { path in
                        Button(FileManager.default.displayName(atPath: path).replacingOccurrences(of: ".app", with: "")) {
                            controller.openWith(URL(fileURLWithPath: path))
                        }
                    }
                } label: { Image(systemName: "arrow.up.forward.app") }
                    .menuStyle(.borderlessButton).fixedSize().help(L("Open With"))
            }
            Button { hideSensitive() } label: { Image(systemName: "eye.slash") }
                .buttonStyle(.borderless).disabled(model.busy != nil)
                .help(L("Hide Sensitive Info: cover e-mail addresses, card numbers, IP addresses and keys"))
            Button { model.showBeautify.toggle() } label: { Image(systemName: "sparkles") }
                .buttonStyle(.borderless)
                .background(RoundedRectangle(cornerRadius: 5).fill(model.showBeautify ? Color.accentColor.opacity(0.25) : .clear))
                .help(L("Beautify: background, padding, corners, shadow, sizes for social sites"))
            if let busy = model.busy {
                ProgressView().controlSize(.small)
                Text(busy).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .buttonStyle(.borderless).disabled(!model.stack.canUndo).help(L("Undo (⌘Z)"))
            Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .buttonStyle(.borderless).disabled(!model.stack.canRedo).help(L("Redo (⇧⌘Z)"))
            Button { model.deleteSelected() } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless).disabled(model.selected == nil).help(L("Delete the selected mark (⌫)"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

/// The selected mark's (or the current tool's) colour, size and options. Only what applies is shown.
private struct StyleBar: View {
    @ObservedObject var model: EditorModel
    var body: some View {
        let t = model.styleTool
        HStack(spacing: 12) {
            if [.select, .crop].contains(t) {
                Text(t == .crop ? L("Drag the area to keep, then press Return or Apply Crop.")
                                : L("Click a mark to change it. Drag to move it, or its handles to resize it."))
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                if ![.blur, .pixelate, .spotlight].contains(t) { colours }
                if [.blur, .pixelate, .redact].contains(t) {
                    Text(L("Covered text is always made unreadable, whatever the strength.")).font(.caption).foregroundStyle(.secondary)
                }
                if [.rectangle, .ellipse, .line, .arrow, .pen, .highlighter, .magnifier].contains(t) {
                    slider(L("Width"), value: Binding(get: { model.style.width }, set: { var s = model.style; s.width = $0; model.style = s }),
                           range: 1...(t == .highlighter ? 40 : 20), format: "%.0f")
                }
                if [.rectangle, .ellipse].contains(t) {
                    Toggle(L("Filled"), isOn: Binding(get: { model.style.filled }, set: { var s = model.style; s.filled = $0; model.style = s }))
                }
                if [.text, .counter].contains(t) {
                    slider(L("Size"), value: Binding(get: { model.style.fontSize }, set: { var s = model.style; s.fontSize = $0; model.style = s }),
                           range: 10...96, format: "%.0f")
                }
                if t == .text {
                    Toggle(L("Background"), isOn: Binding(get: { model.style.textBackground }, set: { var s = model.style; s.textBackground = $0; model.style = s }))
                }
                if t == .counter {
                    Picker("", selection: Binding(get: { model.style.counterStyle }, set: { var s = model.style; s.counterStyle = $0; model.style = s })) {
                        ForEach(CounterStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.labelsHidden().frame(width: 100)
                }
                if t == .blur || t == .pixelate {
                    slider(L("Strength"), value: Binding(get: { model.style.strength }, set: { var s = model.style; s.strength = $0; model.style = s }),
                           range: 4...40, format: "%.0f")
                }
                if t == .spotlight {
                    slider(L("Darkness"), value: Binding(get: { model.style.strength }, set: { var s = model.style; s.strength = $0; model.style = s }),
                           range: 0.2...0.9, format: "%.1f")
                }
                if t == .magnifier {
                    slider(L("Zoom"), value: Binding(get: { model.style.strength }, set: { var s = model.style; s.strength = $0; model.style = s }),
                           range: 1.5...6, format: "%.1f×")
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
    }

    private var colours: some View {
        HStack(spacing: 4) {
            ForEach(RGBA.palette, id: \.self) { c in
                Button {
                    var s = model.style; s.color = c; model.style = s
                } label: {
                    Circle().fill(Color(cgColor: c.cgColor)).frame(width: 18, height: 18)
                        .overlay(Circle().stroke(model.style.color == c ? Color.accentColor : Color.secondary.opacity(0.5),
                                                 lineWidth: model.style.color == c ? 2.5 : 1))
                }.buttonStyle(.plain)
            }
            ColorPicker("", selection: Binding(
                get: { Color(cgColor: model.style.color.cgColor) },
                set: { c in
                    guard let rgb = NSColor(c).usingColorSpace(.sRGB) else { return }
                    var s = model.style
                    s.color = RGBA(rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent)
                    model.style = s
                }), supportsOpacity: true).labelsHidden().frame(width: 30)
        }
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, format: String) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.callout)
            Slider(value: value, in: range).frame(width: 110)
            Text(String(format: format, value.wrappedValue)).font(.callout).monospacedDigit().frame(width: 36, alignment: .leading)
        }
    }
}

private struct FinishBar: View {
    @ObservedObject var model: EditorModel
    let controller: EditorWindowController

    /// The size of what Done, Copy and Save produce (with the background, or a site's exact size).
    private var outputPixels: CGSize {
        let out = model.doc.outputRect.size
        guard let b = model.doc.backdrop, b.enabled else { return CGSize(width: out.width * model.scale, height: out.height * model.scale) }
        if let exact = b.ratio.pixelSize { return exact }
        let c = b.layout(content: out).canvas
        return CGSize(width: (c.width * model.scale).rounded(), height: (c.height * model.scale).rounded())
    }
    var body: some View {
        HStack(spacing: 8) {
            Button { controller.setZoom(controller.zoom / 1.25) } label: { Image(systemName: "minus.magnifyingglass") }
                .buttonStyle(.borderless).help(L("Zoom Out (⌘−)"))
            Menu("\(Int((controller.zoom * 100).rounded())) %") {
                Button(L("Fit in Window (⌘9)")) { controller.zoomToFit() }
                Button(L("Actual Size (⌘0)")) { controller.setZoom(1) }
                ForEach([50, 200, 400], id: \.self) { z in Button("\(z) %") { controller.setZoom(CGFloat(z) / 100) } }
            }.menuStyle(.borderlessButton).fixedSize()
            Button { controller.setZoom(controller.zoom * 1.25) } label: { Image(systemName: "plus.magnifyingglass") }
                .buttonStyle(.borderless).help(L("Zoom In (⌘+)"))
            let out = outputPixels
            Text("\(Int(out.width)) × \(Int(out.height)) px").font(.callout).foregroundStyle(.secondary).monospacedDigit()
            if model.cropDraft != nil {
                Button(L("Apply Crop")) { model.applyCrop() }.keyboardShortcut(.defaultAction)
                Button(L("Cancel")) { model.cropDraft = nil; model.tool = .select }
            } else if model.doc.crop != nil {
                Button(L("Undo Crop")) { model.resetCrop() }
            }
            Spacer(minLength: 8)
            Button { controller.pin() } label: { Label(L("Pin"), systemImage: "pin") }.help(L("Pin to the screen (⌘P)"))
            ShareButton(controller: controller).fixedSize()
            Button { controller.copyPicture() } label: { Label(L("Copy"), systemImage: "doc.on.doc") }.help(L("Copy the picture (⌘C)"))
            Button(L("Save As…")) { controller.saveAs() }.help(L("Save as a picture or an editable copy (⇧⌘S)"))
            if model.cropDraft == nil {
                Button(L("Done")) { controller.done() }.keyboardShortcut(.defaultAction).help(L("Copy and save (Return or ⌘S)"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

/// The Share button needs a view to anchor the macOS share menu to.
private struct ShareButton: NSViewRepresentable {
    let controller: EditorWindowController
    func makeNSView(context: Context) -> NSButton {
        let b = NSButton(title: L("Share"), image: NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)!,
                         target: context.coordinator, action: #selector(Coordinator.share(_:)))
        b.bezelStyle = .rounded
        b.toolTip = L("Share with Messages, Mail, AirDrop and more")
        return b
    }
    func updateNSView(_ nsView: NSButton, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(controller) }
    final class Coordinator: NSObject {
        let controller: EditorWindowController
        init(_ c: EditorWindowController) { controller = c }
        @objc func share(_ sender: NSButton) { controller.share(from: sender) }
    }
}

/// Beautify: the background behind the picture, its shape and a watermark; presets; and the switch that puts every
/// screenshot on this background automatically.
private struct BeautifyPanel: View {
    @ObservedObject var model: EditorModel
    let controller: EditorWindowController
    @State private var presetName = ""

    private func binding<T>(_ kp: WritableKeyPath<Backdrop, T>) -> Binding<T> {
        Binding(get: { model.backdrop[keyPath: kp] }, set: { v in
            var b = model.backdrop
            b[keyPath: kp] = v
            if kp != \Backdrop.enabled { b.enabled = true }
            model.setBackdrop(b)
        })
    }

    private func colour(_ kp: WritableKeyPath<Backdrop, RGBA>) -> Binding<Color> {
        Binding(get: { Color(cgColor: model.backdrop[keyPath: kp].cgColor) }, set: { c in
            guard let rgb = NSColor(c).usingColorSpace(.sRGB) else { return }
            binding(kp).wrappedValue = RGBA(rgb.redComponent, rgb.greenComponent, rgb.blueComponent)
        })
    }

    private func slider(_ title: String, _ kp: WritableKeyPath<Backdrop, Double>, _ range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack { Text(title); Spacer(); Text("\(Int(model.backdrop[keyPath: kp]))").monospacedDigit().foregroundStyle(.secondary) }
            Slider(value: binding(kp), in: range)
        }
    }

    var body: some View {
        let b = model.backdrop
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Toggle(L("Background"), isOn: binding(\.enabled)).toggleStyle(.switch).font(.headline)
                Picker(L("Fill"), selection: binding(\.fill)) {
                    Text(L("Gradient")).tag(Backdrop.Fill.gradient)
                    Text(L("Colour")).tag(Backdrop.Fill.solid)
                    Text(L("Matched to the picture")).tag(Backdrop.Fill.matched)
                    Text(L("Transparent")).tag(Backdrop.Fill.transparent)
                }
                if b.fill == .gradient {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(48), spacing: 6), count: 4), spacing: 6) {
                        ForEach(Backdrop.gradients, id: \.0) { name, from, to in
                            Button {
                                var n = model.backdrop; n.from = from; n.to = to; n.enabled = true; model.setBackdrop(n)
                            } label: {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(LinearGradient(colors: [Color(cgColor: from.cgColor), Color(cgColor: to.cgColor)], startPoint: .topLeading, endPoint: .bottomTrailing))
                                    .frame(width: 48, height: 32)
                                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(b.from == from && b.to == to ? Color.accentColor : .clear, lineWidth: 2))
                            }.buttonStyle(.plain).help(L(name))
                        }
                    }
                    HStack {
                        ColorPicker(L("From"), selection: colour(\.from), supportsOpacity: false)
                        ColorPicker(L("To"), selection: colour(\.to), supportsOpacity: false)
                    }
                    slider(L("Angle"), \.gradientAngle, 0...360)
                } else if b.fill == .solid {
                    ColorPicker(L("Colour"), selection: colour(\.from), supportsOpacity: false)
                }
                slider(L("Padding"), \.padding, 0...200)
                slider(L("Rounded corners"), \.cornerRadius, 0...40)
                slider(L("Shadow"), \.shadow, 0...60)
                Toggle(L("Thin border"), isOn: binding(\.border))
                Picker(L("Size"), selection: binding(\.ratio)) {
                    ForEach(Backdrop.Ratio.allCases, id: \.self) { Text(L($0.title)).tag($0) }
                }
                TextField(L("Watermark (your name or site)"), text: binding(\.watermark)).textFieldStyle(.roundedBorder)
                if !b.watermark.isEmpty {
                    Picker(L("Corner"), selection: binding(\.watermarkCorner)) {
                        Text(L("Bottom right")).tag(Backdrop.Corner.bottomRight)
                        Text(L("Bottom left")).tag(Backdrop.Corner.bottomLeft)
                        Text(L("Bottom centre")).tag(Backdrop.Corner.bottomCentre)
                        Text(L("Top right")).tag(Backdrop.Corner.topRight)
                        Text(L("Top left")).tag(Backdrop.Corner.topLeft)
                    }
                }
                Divider()
                presets
                if let app = controller.app {
                    Toggle(L("Put every screenshot on this background"), isOn: Binding(
                        get: { app.model.settings.beautifyEveryCapture },
                        set: { app.model.settings.beautifyEveryCapture = $0; model.objectWillChange.send() }))
                    Text(L("Copied and saved with the background, straight after capturing.")).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(14)
        }
    }

    @ViewBuilder private var presets: some View {
        if let app = controller.app {
            Text(L("Presets")).font(.headline)
            let names = app.model.settings.backdropPresets.keys.sorted()
            ForEach(names, id: \.self) { name in
                HStack {
                    Button(name) {
                        if var p = app.model.settings.backdropPresets[name] { p.enabled = true; model.setBackdrop(p) }
                    }
                    Spacer()
                    Button { app.model.settings.backdropPresets[name] = nil; model.objectWillChange.send() } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless).help(L("Delete this preset"))
                }
            }
            HStack {
                TextField(L("Name"), text: $presetName).textFieldStyle(.roundedBorder)
                Button(L("Save")) {
                    let n = presetName.trimmingCharacters(in: .whitespaces)
                    guard !n.isEmpty else { return }
                    app.model.settings.backdropPresets[n] = model.backdrop
                    presetName = ""
                    model.objectWillChange.send()
                }.disabled(presetName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }
}
