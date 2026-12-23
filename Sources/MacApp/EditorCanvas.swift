import AppKit
import CaptureCore

/// A tool's look: each tool remembers its own (an arrow stays red and thick while the highlighter stays yellow).
struct MarkStyle: Equatable {
    var color = RGBA.red
    var width = 4.0
    var filled = false
    var fontSize = 24.0
    var textBackground = false
    var counterStyle = CounterStyle.numbers
    var strength = 0.0

    static func defaults(for tool: EditorTool) -> MarkStyle {
        var s = MarkStyle()
        switch tool {
        case .arrow: s.width = 5
        case .highlighter: s.color = .yellow; s.width = 18
        case .counter: s.fontSize = 22
        case .magnifier: s.color = .white; s.width = 3
        default: break
        }
        if let k = tool.kind { s.strength = Annotation.defaultStrength(k) }
        return s
    }

    func apply(to a: inout Annotation) {
        a.color = color; a.width = width; a.filled = filled; a.fontSize = fontSize
        a.textBackground = textBackground; a.counterStyle = counterStyle; a.strength = strength
    }

    init() {}
    init(_ a: Annotation) {
        color = a.color; width = a.width; filled = a.filled; fontSize = a.fontSize
        textBackground = a.textBackground; counterStyle = a.counterStyle; strength = a.strength
    }
}

/// Everything the editor window shows: the marks, the chosen tool and style, the selection, undo, the crop.
final class EditorModel: ObservableObject {
    let renderer: EditorRenderer
    @Published var doc: EditorDocument { didSet { redraw() } }
    @Published var tool: EditorTool = .arrow { didSet { if tool != .select { selected = nil }; if tool != .crop { cropDraft = nil } } }
    @Published var selected: UUID? { didSet { redraw() } }
    @Published var cropDraft: CGRect? { didSet { redraw() } }
    @Published private(set) var dirty = false
    @Published private var styles: [EditorTool: MarkStyle] = [:]
    private(set) var stack = EditStack<EditorDocument>()
    private var lastCoalesce: (String, Date)?
    /// The file the picture came from (a capture, an opened picture or an editable copy).
    var source: URL?
    var redraw: () -> Void = {}
    /// Tells the app the background changed (it becomes the starting background for the next picture).
    var onBackdropChange: (Backdrop) -> Void = { _ in }
    @Published var showBeautify = false
    @Published var busy: String?
    private let work = DispatchQueue(label: "editor", qos: .userInitiated)

    init(image: CGImage, scale: CGFloat, source: URL? = nil, document: EditorDocument? = nil) {
        renderer = EditorRenderer(base: image, scale: scale)
        if let document { renderer.orient(document.orientation) }
        doc = document ?? EditorDocument(size: renderer.pointSize, scale: Double(scale))
        self.source = source
    }

    // MARK: Style

    var selectedAnnotation: Annotation? { selected.flatMap { id in doc.annotations.first { $0.id == id } } }

    /// The tool whose style the bar shows: the selected mark's, or the current tool's.
    var styleTool: EditorTool { selectedAnnotation.flatMap { EditorTool(rawValue: $0.kind.rawValue) } ?? tool }

    var style: MarkStyle {
        get {
            if let a = selectedAnnotation { return MarkStyle(a) }
            return styles[tool] ?? .defaults(for: tool)
        }
        set {
            styles[styleTool] = newValue
            if let id = selected { change(coalescing: "style") { d in
                if let i = d.annotations.firstIndex(where: { $0.id == id }) {
                    newValue.apply(to: &d.annotations[i])
                    if d.annotations[i].kind == .text { EditorModel.fitText(&d.annotations[i]) }
                    if d.annotations[i].kind == .counter {
                        let b = d.annotations[i].box
                        EditorModel.fitCounter(&d.annotations[i], around: CGPoint(x: b.midX, y: b.midY))
                    }
                }
            } }
            objectWillChange.send()
        }
    }

    func newMark(_ kind: AnnotationKind, at p: CGPoint) -> Annotation {
        var a = Annotation(kind: kind, points: kind.isPath ? [p] : [p, p])
        (styles[EditorTool(rawValue: kind.rawValue) ?? tool] ?? .defaults(for: EditorTool(rawValue: kind.rawValue) ?? tool)).apply(to: &a)
        if kind == .counter { a.number = doc.nextCounter }
        return a
    }

    /// A step number's box: a circle around its middle, sized by its font.
    static func fitCounter(_ a: inout Annotation, around c: CGPoint) {
        let r = a.fontSize * 0.75
        a.points = [CGPoint(x: c.x - r, y: c.y - r), CGPoint(x: c.x + r, y: c.y + r)]
    }

    static func fitText(_ a: inout Annotation) {
        guard let o = a.points.first else { return }
        let s = EditorRenderer.textSize(a)
        a.points = [o, CGPoint(x: o.x + s.width, y: o.y + s.height)]
    }

    // MARK: Changes and undo

    /// Changes the document as one undoable step. Steps with the same `coalescing` key within a second merge (a
    /// slider being dragged is one step, not fifty).
    func change(coalescing key: String? = nil, _ body: (inout EditorDocument) -> Void) {
        let before = doc
        var d = doc
        body(&d)
        guard d != before else { return }
        let now = Date()
        if let key, let last = lastCoalesce, last.0 == key, now.timeIntervalSince(last.1) < 1 {
        } else {
            stack.record(before)
        }
        lastCoalesce = key.map { ($0, now) }
        doc = d
        dirty = true
    }

    /// Records a change that was made live (while dragging), from the state before it.
    func commit(from before: EditorDocument) {
        guard doc != before else { return }
        stack.record(before)
        lastCoalesce = nil
        dirty = true
        objectWillChange.send()
    }

    func undo() {
        guard let s = stack.undo(doc) else { return NSSound.beep() }
        doc = s
        if let id = selected, !doc.annotations.contains(where: { $0.id == id }) { selected = nil }
        lastCoalesce = nil
        dirty = true
    }

    func redo() {
        guard let s = stack.redo(doc) else { return NSSound.beep() }
        doc = s
        lastCoalesce = nil
        dirty = true
    }

    func markSaved() { dirty = false }

    // MARK: Selection commands

    func deleteSelected() {
        guard let id = selected else { return }
        change { $0.annotations.removeAll { $0.id == id } }
        selected = nil
    }

    func duplicateSelected() {
        guard var a = selectedAnnotation else { return }
        a = a.moved(by: CGVector(dx: 20, dy: 20))
        a.id = UUID()
        if a.kind == .counter { a.number = doc.nextCounter }
        let copy = a
        change { $0.annotations.append(copy) }
        selected = copy.id
    }

    func nudge(_ d: CGVector) {
        guard let id = selected else { return }
        change(coalescing: "nudge") { doc in
            if let i = doc.annotations.firstIndex(where: { $0.id == id }) { doc.annotations[i] = doc.annotations[i].moved(by: d) }
        }
    }

    func bringToFront() {
        guard let a = selectedAnnotation else { return }
        change { $0.annotations.removeAll { $0.id == a.id }; $0.annotations.append(a) }
    }

    func sendToBack() {
        guard let a = selectedAnnotation else { return }
        change { $0.annotations.removeAll { $0.id == a.id }; $0.annotations.insert(a, at: 0) }
    }

    func clearAll() {
        change { $0.annotations.removeAll() }
        selected = nil
    }

    // MARK: Beautify

    var backdrop: Backdrop { doc.backdrop ?? Backdrop() }

    func setBackdrop(_ b: Backdrop) {
        change(coalescing: "backdrop") { $0.backdrop = b }
        onBackdropChange(b)
    }

    // MARK: Redaction

    /// Makes a blur or pixelate mark strong enough that the text under it can't be read: reads the text there and
    /// raises the mark's floor to suit the tallest line (in the background; `wait` for the self-test).
    func updateFloor(_ id: UUID, wait: Bool = false) {
        guard let a = doc.annotations.first(where: { $0.id == id }), a.kind == .blur || a.kind == .pixelate else { return }
        let base = renderer.orient(doc.orientation), scale = renderer.scale, box = a.box, kind = a.kind
        let job = {
            let h = Redaction.tallestText(in: base, scale: scale, box: box)
            let floor = SensitiveText.strengthFloor(textHeight: h, kind: kind)
            let apply = {
                guard let i = self.doc.annotations.firstIndex(where: { $0.id == id }), self.doc.annotations[i].box == box else { return }
                // Derived, not a user change: no undo step.
                self.doc.annotations[i].floor = floor > 0 ? floor : nil
            }
            if wait { apply() } else { DispatchQueue.main.async(execute: apply) }
        }
        if wait { job() } else { work.async(execute: job) }
    }

    /// Hide Sensitive Info: covers e-mail addresses, card numbers, IP addresses, keys and the listed words, as one
    /// undoable step. `done` gets what was found (nil if the text couldn't be read).
    func hideSensitive(kinds: Set<SensitiveText.Kind>, words: [String], style: AnnotationKind, wait: Bool = false,
                       done: @escaping ([Redaction.Found]?) -> Void) {
        let base = renderer.orient(doc.orientation), scale = renderer.scale
        busy = L("Looking for sensitive information…")
        let job = {
            let found = try? Redaction.find(in: base, scale: scale, kinds: kinds, words: words)
            let apply = {
                self.busy = nil
                if let found, !found.isEmpty {
                    // Skip what is already covered.
                    let existing = self.doc.annotations.filter { $0.kind.hides }.map(\.box)
                    let fresh = found.filter { f in !existing.contains { $0.contains(f.box.insetBy(dx: 2, dy: 2)) } }
                    let marks = Redaction.marks(for: fresh, style: style)
                    self.change { $0.annotations.append(contentsOf: marks) }
                }
                done(found)
            }
            if wait { apply() } else { DispatchQueue.main.async(execute: apply) }
        }
        if wait { job() } else { work.async(execute: job) }
    }

    // MARK: Crop

    func applyCrop() {
        guard let r = cropDraft?.intersection(CGRect(origin: .zero, size: doc.size)), r.width >= 4, r.height >= 4 else { return }
        change { $0.crop = r.integral }
        cropDraft = nil
        tool = .select
    }

    func resetCrop() { change { $0.crop = nil } }

    // MARK: Rotate and flip (the marks turn with the picture; words stay upright)

    func rotate(clockwise: Bool) {
        change { $0 = $0.rotated(clockwise: clockwise) }
        renderer.orient(doc.orientation)
        redraw()
    }

    func flip(horizontally: Bool) {
        change { $0 = $0.flipped(horizontally: horizontally) }
        renderer.orient(doc.orientation)
        redraw()
    }

    // MARK: Output

    var flattened: CGImage? { renderer.flattened(doc) }
    var scale: CGFloat { renderer.scale }

    /// An editable copy (the original picture and the marks).
    func projectData() throws -> Data {
        guard let png = ImageFile.encode(renderer.base, format: .png, quality: 1, scale: renderer.scale) else { throw CocoaError(.fileWriteUnknown) }
        return try EditorProject(document: doc, picture: png).encoded()
    }
}

/// The drawing surface: shows the picture and marks at their size in points (the scroll view around it zooms), and
/// turns pointer and key presses into marks.
final class EditorCanvas: NSView, NSTextViewDelegate {
    let model: EditorModel
    var onDone: () -> Void = {}
    var onClose: () -> Void = {}

    private enum Drag {
        case none
        case create(UUID, start: CGPoint)
        case move(UUID, start: CGPoint, original: Annotation)
        case handle(UUID, index: Int, original: Annotation)
        case crop(start: CGPoint)
    }
    private var drag = Drag.none
    private var before: EditorDocument?
    private var textView: NSTextView?
    private var editingID: UUID?
    private var editingBefore: EditorDocument?

    init(model: EditorModel) {
        self.model = model
        super.init(frame: CGRect(origin: .zero, size: model.doc.size))
        model.redraw = { [weak self] in self?.updateFrame(); self?.needsDisplay = true }
        updateFrame()
    }

    /// With Beautify on (and not cropping), the view shows the background too and the picture sits inside it.
    var layout: (canvas: CGSize, offset: CGVector, backdrop: Backdrop?, content: CGRect) {
        let out = model.doc.outputRect
        guard let b = model.doc.backdrop, b.enabled, model.tool != .crop else {
            return (model.doc.size, .zero, nil, CGRect(origin: .zero, size: model.doc.size))
        }
        let (canvas, content) = b.layout(content: out.size)
        return (canvas, CGVector(dx: content.minX - out.minX, dy: content.minY - out.minY), b, content)
    }

    private func updateFrame() {
        let size = layout.canvas
        if frame.size != size { setFrameSize(size) }
    }

    /// A pointer position in the picture's points.
    private func docPoint(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil), o = layout.offset
        return CGPoint(x: p.x - o.dx, y: p.y - o.dy)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let lay = layout
        if let b = lay.backdrop {
            model.renderer.drawBackground(b, canvas: lay.canvas, content: lay.content, ctx: ctx)
            ctx.saveGState()
            ctx.addPath(model.renderer.contentShape(b, lay.content))
            ctx.clip()
            ctx.translateBy(x: lay.offset.dx, y: lay.offset.dy)
            model.renderer.draw(model.doc, in: ctx, skipping: editingID)
            ctx.restoreGState()
            model.renderer.drawOverlay(b, canvas: lay.canvas, content: lay.content, ctx: ctx)
            ctx.translateBy(x: lay.offset.dx, y: lay.offset.dy)
        } else {
            model.renderer.draw(model.doc, in: ctx, skipping: editingID)
        }
        let full = CGRect(origin: .zero, size: model.doc.size)
        // The cropped-away part stays visible but dark, so the crop can be changed or reset.
        if lay.backdrop == nil, let crop = model.cropDraft ?? model.doc.crop {
            let path = CGMutablePath()
            path.addRect(full)
            path.addRect(crop)
            ctx.addPath(path)
            ctx.setFillColor(CGColor(gray: 0, alpha: model.cropDraft != nil ? 0.5 : 0.7))
            ctx.fillPath(using: .evenOdd)
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.9))
            ctx.setLineWidth(1 / zoom)
            ctx.setLineDash(phase: 0, lengths: [5 / zoom, 4 / zoom])
            ctx.stroke(crop)
            ctx.setLineDash(phase: 0, lengths: [])
        }
        if let a = model.selectedAnnotation, a.id != editingID {
            let b = a.bounds.insetBy(dx: -3 / zoom, dy: -3 / zoom)
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(1 / zoom)
            ctx.setLineDash(phase: 0, lengths: [4 / zoom, 3 / zoom])
            ctx.stroke(b)
            ctx.setLineDash(phase: 0, lengths: [])
            for h in a.handles {
                let s = 8 / zoom
                let r = CGRect(x: h.x - s / 2, y: h.y - s / 2, width: s, height: s)
                ctx.setFillColor(.white)
                ctx.fillEllipse(in: r)
                ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
                ctx.strokeEllipse(in: r)
            }
        }
    }

    /// The scroll view's zoom, so lines drawn for the editor itself stay one screen pixel thick.
    private var zoom: CGFloat { enclosingScrollView?.magnification ?? 1 }

    // MARK: Pointer (split from the events so the self-test can drive it)

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        pointerDown(docPoint(event), shift: event.modifierFlags.contains(.shift), clicks: event.clickCount)
    }
    override func mouseDragged(with event: NSEvent) {
        pointerDragged(docPoint(event), shift: event.modifierFlags.contains(.shift))
    }
    override func mouseUp(with event: NSEvent) { pointerUp() }

    override func rightMouseDown(with event: NSEvent) {
        let p = docPoint(event)
        if let a = model.doc.hit(p, tolerance: 6 / zoom) { model.selected = a.id }
        guard model.selected != nil else { return }
        let m = NSMenu()
        for (title, sel) in [(L("Duplicate"), #selector(duplicateItem)), (L("Bring to Front"), #selector(frontItem)),
                             (L("Send to Back"), #selector(backItem)), (L("Delete"), #selector(deleteItem))] {
            let i = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            i.target = self
            m.addItem(i)
        }
        NSMenu.popUpContextMenu(m, with: event, for: self)
    }
    @objc private func duplicateItem() { model.duplicateSelected() }
    @objc private func frontItem() { model.bringToFront() }
    @objc private func backItem() { model.sendToBack() }
    @objc private func deleteItem() { model.deleteSelected() }

    func pointerDown(_ p: CGPoint, shift: Bool = false, clicks: Int = 1) {
        endTextEditing()
        before = model.doc
        let tol = 6 / zoom
        // Double-click a text mark to change its words, whatever the tool.
        if clicks == 2, let a = model.doc.hit(p, tolerance: tol), a.kind == .text {
            model.selected = a.id
            beginTextEditing(a.id)
            drag = .none
            return
        }
        // A handle of the selected mark can be dragged with any drawing tool.
        if let a = model.selectedAnnotation, let i = a.handles.firstIndex(where: { hypot($0.x - p.x, $0.y - p.y) <= 8 / zoom }) {
            drag = .handle(a.id, index: i, original: a)
            return
        }
        switch model.tool {
        case .select:
            if let a = model.doc.hit(p, tolerance: tol) {
                model.selected = a.id
                drag = .move(a.id, start: p, original: a)
            } else {
                model.selected = nil
                drag = .none
            }
        case .crop:
            model.cropDraft = CGRect(origin: p, size: .zero)
            drag = .crop(start: p)
        case .text:
            if let a = model.doc.hit(p, tolerance: tol), a.kind == .text {
                model.selected = a.id
                beginTextEditing(a.id)
                drag = .none
                return
            }
            var a = model.newMark(.text, at: p)
            EditorModel.fitText(&a)
            model.doc.annotations.append(a)
            model.selected = a.id
            beginTextEditing(a.id)
            drag = .none
        case .counter:
            // Clicking an existing step number moves it rather than adding another.
            if let a = model.doc.hit(p, tolerance: tol), a.kind == .counter {
                model.selected = a.id
                drag = .move(a.id, start: p, original: a)
                return
            }
            var a = model.newMark(.counter, at: p)
            EditorModel.fitCounter(&a, around: p)
            model.doc.annotations.append(a)
            model.selected = a.id
            drag = .move(a.id, start: p, original: a)
        default:
            guard let kind = model.tool.kind else { return }
            let a = model.newMark(kind, at: p)
            model.doc.annotations.append(a)
            model.selected = nil
            drag = .create(a.id, start: p)
        }
    }

    func pointerDragged(_ p: CGPoint, shift: Bool = false) {
        switch drag {
        case .none: break
        case let .create(id, start):
            update(id) { a in
                if a.kind.isPath {
                    if let last = a.points.last, hypot(last.x - p.x, last.y - p.y) < 1.5 / self.zoom { return }
                    a.points.append(p)
                } else {
                    a.points = [start, shift ? Annotation.constrained(from: start, to: p, kind: a.kind) : p]
                }
            }
        case let .move(id, start, original):
            update(id) { a in a = original.moved(by: CGVector(dx: p.x - start.x, dy: p.y - start.y)) }
        case let .handle(id, index, original):
            update(id) { a in a = original.dragging(handle: index, to: p) }
        case let .crop(start):
            let end = shift ? Annotation.constrained(from: start, to: p, kind: .rectangle) : p
            model.cropDraft = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
                .intersection(CGRect(origin: .zero, size: model.doc.size))
        }
    }

    func pointerUp() {
        switch drag {
        case let .create(id, _), let .handle(id, _, _): floorCheck = id
        default: floorCheck = nil
        }
        if case let .create(id, _) = drag {
            if let a = model.doc.annotations.first(where: { $0.id == id }), a.isTiny {
                model.doc.annotations.removeAll { $0.id == id }
                // A click with a drawing tool on an existing mark selects it.
                if let p = a.points.first, let hit = model.doc.hit(p, tolerance: 6 / zoom) { model.selected = hit.id }
            } else {
                model.selected = id
            }
        }
        if case .crop = drag, let r = model.cropDraft, r.width < 4 || r.height < 4 { model.cropDraft = nil }
        drag = .none
        if let before, editingID == nil { model.commit(from: before) }
        before = nil
        if let id = floorCheck { model.updateFloor(id, wait: System.selfTest) }
        floorCheck = nil
    }
    private var floorCheck: UUID?

    private func update(_ id: UUID, _ body: (inout Annotation) -> Void) {
        guard let i = model.doc.annotations.firstIndex(where: { $0.id == id }) else { return }
        body(&model.doc.annotations[i])
    }

    // MARK: Text

    func beginTextEditing(_ id: UUID) {
        guard let a = model.doc.annotations.first(where: { $0.id == id }), let origin = a.points.first else { return }
        editingID = id
        editingBefore = before ?? model.doc
        before = nil
        let o = layout.offset
        let tv = NSTextView(frame: CGRect(origin: CGPoint(x: origin.x + o.dx, y: origin.y + o.dy), size: EditorRenderer.textSize(a)))
        tv.string = a.text
        tv.font = NSFont.systemFont(ofSize: a.fontSize, weight: .semibold)
        tv.textColor = NSColor(cgColor: (a.textBackground ? a.color.contrasting : a.color).cgColor)
        tv.insertionPointColor = tv.textColor ?? .labelColor
        tv.drawsBackground = a.textBackground
        tv.backgroundColor = NSColor(cgColor: a.color.cgColor) ?? .clear
        tv.textContainerInset = CGSize(width: EditorRenderer.textPadding - 5, height: EditorRenderer.textPadding)
        tv.textContainer?.lineFragmentPadding = 5
        tv.isRichText = false
        tv.allowsUndo = true
        tv.delegate = self
        tv.wantsLayer = true
        tv.layer?.borderColor = NSColor.controlAccentColor.cgColor
        tv.layer?.borderWidth = 1
        tv.layer?.cornerRadius = 4
        addSubview(tv)
        window?.makeFirstResponder(tv)
        tv.selectAll(nil)
        textView = tv
        needsDisplay = true
    }

    func textDidChange(_ notification: Notification) {
        guard let tv = textView, let id = editingID else { return }
        update(id) { a in a.text = tv.string; EditorModel.fitText(&a) }
        if let a = model.doc.annotations.first(where: { $0.id == id }) { tv.frame.size = EditorRenderer.textSize(a) }
    }

    func textView(_ textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(cancelOperation(_:)) { endTextEditing(); return true }
        // ⌘↩ finishes; ↩ is a new line.
        if sel == #selector(insertNewline(_:)), NSApp.currentEvent?.modifierFlags.contains(.command) == true { endTextEditing(); return true }
        return false
    }

    /// Typing into the mark (used by the self-test, which has no keyboard).
    func typeText(_ s: String) {
        textView?.string = s
        textDidChange(Notification(name: NSText.didChangeNotification))
    }

    func endTextEditing() {
        guard let tv = textView, let id = editingID else { return }
        textView = nil
        editingID = nil
        tv.removeFromSuperview()
        let text = tv.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : tv.string
        if text.isEmpty {
            model.doc.annotations.removeAll { $0.id == id }
            model.selected = nil
        } else {
            update(id) { a in a.text = text; EditorModel.fitText(&a) }
        }
        if let b = editingBefore { model.commit(from: b) }
        editingBefore = nil
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    var isEditingText: Bool { editingID != nil }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let step: CGFloat = flags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 51, 117: model.deleteSelected()                      // delete, forward delete
        case 123: model.nudge(CGVector(dx: -step, dy: 0))
        case 124: model.nudge(CGVector(dx: step, dy: 0))
        case 125: model.nudge(CGVector(dx: 0, dy: step))
        case 126: model.nudge(CGVector(dx: 0, dy: -step))
        case 53:                                                   // Esc
            if model.cropDraft != nil { model.cropDraft = nil; model.tool = .select }
            else if model.selected != nil { model.selected = nil }
            else { onClose() }
        case 36, 76:                                               // Return, Enter
            if model.cropDraft != nil { model.applyCrop() } else { onDone() }
        default:
            if flags.subtracting(.shift).isEmpty, let c = event.charactersIgnoringModifiers?.lowercased().first,
               let t = EditorTool.allCases.first(where: { $0.key == c }) {
                model.tool = t
            } else {
                super.keyDown(with: event)
            }
        }
    }

    @objc func undo(_ sender: Any?) { model.undo() }
    @objc func redo(_ sender: Any?) { model.redo() }
    @objc func delete(_ sender: Any?) { model.deleteSelected() }
}

/// Keeps the picture in the middle of the editor when it's smaller than the window.
final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var r = super.constrainBoundsRect(proposed)
        guard let doc = documentView else { return r }
        if r.width > doc.frame.width { r.origin.x = (doc.frame.width - r.width) / 2 }
        if r.height > doc.frame.height { r.origin.y = (doc.frame.height - r.height) / 2 }
        return r
    }
}
