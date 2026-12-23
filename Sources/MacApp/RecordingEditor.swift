import AVFoundation
import AppKit
import CaptureCore
import SwiftUI

/// The recording editor: trim, cut, speed, zoom (automatic from clicks, or by hand), crop and background, then export
/// a new small file. The recording itself is never changed; edits are kept so the editor reopens where it was left.
final class RecordingEditorModel: ObservableObject {
    let url: URL
    let store: RecordingDataStore?
    private(set) var track: RecordingTrack?
    private(set) var composer: VideoComposer?
    @Published private(set) var edit: RecordingEdit
    /// Seconds of the original under the playhead.
    @Published var playhead = 0.0
    /// A stretch chosen on the ruler, for Cut, Zoom and Speed.
    @Published var selection: TimeSpan?
    @Published var selectedZoom: UUID?
    @Published var selectedSpeed: UUID?
    @Published var thumbnails: [CGImage] = []
    @Published var playing = false
    @Published var exportProgress: Double?
    @Published var cropping = false
    @Published var placingZoomTarget = false
    @Published var failure: String?
    @Published var format = ExportFormat.mp4
    let player = AVPlayer()
    private(set) var built: VideoComposer.Built?
    private var undo: [RecordingEdit] = [], redo: [RecordingEdit] = []
    private var timeObserver: Any?
    private var rebuildWork: DispatchWorkItem?
    private var exporter: VideoExporter?

    enum ExportFormat: String, CaseIterable { case mp4, mov, gif
        var title: String { self == .gif ? "GIF" : rawValue.uppercased() }
    }

    var canUndo: Bool { !undo.isEmpty }
    var canRedo: Bool { !redo.isEmpty }

    init(url: URL, store: RecordingDataStore?) {
        self.url = url
        self.store = store
        let side = store?.load(url)
        track = side?.track
        edit = side?.edit ?? RecordingEdit(duration: 0)
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            guard let self, playing else { return }
            playhead = edit.sourceTime(output: t.seconds)
            if t.seconds >= edit.outputDuration - 0.02 { playing = false; player.pause() }
        }
    }

    deinit { if let timeObserver { player.removeTimeObserver(timeObserver) } }

    /// Reads the recording; a first opening makes the automatic zooms from the clicks noted while recording.
    func load() async {
        do {
            let c = try await VideoComposer.load(url, track: track)
            let duration = try await c.asset.load(.duration).seconds
            await MainActor.run {
                composer = c
                if edit.duration <= 0 || abs(edit.duration - duration) > 0.05 {
                    edit = RecordingEdit(duration: duration)
                    edit.makeAutomaticZooms(from: track)
                }
                rebuild(now: true)
            }
            await makeThumbnails(c, duration: duration)
        } catch {
            await MainActor.run { failure = error.localizedDescription }
        }
    }

    private func makeThumbnails(_ c: VideoComposer, duration: Double) async {
        let gen = AVAssetImageGenerator(asset: c.asset)
        gen.maximumSize = CGSize(width: 200, height: 120)
        gen.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 2)
        gen.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 2)
        var out: [CGImage] = []
        let n = 14
        for i in 0..<n {
            if let img = try? await gen.image(at: CMTime(seconds: duration * (Double(i) + 0.5) / Double(n), preferredTimescale: 600)).image { out.append(img) }
        }
        await MainActor.run { thumbnails = out }
    }

    // MARK: Changes

    private var lastKey: String?, lastChange = Date.distantPast

    /// One undo step per change; slider drags (same `key` in quick succession) count as one.
    func change(_ key: String? = nil, _ body: (inout RecordingEdit) -> Void) {
        let before = edit
        body(&edit)
        guard edit != before else { return }
        if key == nil || key != lastKey || Date().timeIntervalSince(lastChange) > 0.8 { undo.append(before) }
        lastKey = key
        lastChange = Date()
        if undo.count > 100 { undo.removeFirst() }
        redo.removeAll()
        changed()
    }

    func undoLast() { guard let e = undo.popLast() else { return }; redo.append(edit); edit = e; changed() }
    func redoLast() { guard let e = redo.popLast() else { return }; undo.append(edit); edit = e; changed() }

    private func changed() {
        store?.save(RecordingSidecar(fileName: url.lastPathComponent, track: track, edit: edit), for: url)
        if selectedZoom.map({ id in !edit.zooms.contains { $0.id == id } }) == true { selectedZoom = nil }
        if selectedSpeed.map({ id in !edit.speeds.contains { $0.id == id } }) == true { selectedSpeed = nil }
        rebuild()
    }

    /// Rebuilds the preview a moment after the last change (dragging a slider changes a lot).
    func rebuild(now: Bool = false) {
        rebuildWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.rebuildNow() }
        rebuildWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (now ? 0 : 0.15), execute: work)
    }

    private func rebuildNow() {
        guard let composer else { return }
        do {
            let b = try composer.build(edit, track: track)
            built = b
            let item = AVPlayerItem(asset: b.composition)
            item.videoComposition = b.videoComposition
            item.audioMix = b.audioMix
            item.audioTimePitchAlgorithm = .spectral
            player.replaceCurrentItem(with: item)
            seek(playhead)
        } catch {
            failure = error.localizedDescription
        }
    }

    // MARK: Playing

    func seek(_ source: Double) {
        var s = min(max(source, edit.trimStart), edit.trimEnd)
        // Inside a cut: jump to where the video carries on.
        if let c = edit.cuts.first(where: { $0.contains(s) }) { s = min(c.end, edit.trimEnd) }
        playhead = s
        let out = edit.outputTime(source: s) ?? 0
        player.seek(to: CMTime(seconds: out, preferredTimescale: 6000), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func togglePlay() {
        if playing { player.pause(); playing = false; return }
        if (edit.outputTime(source: playhead) ?? 0) >= edit.outputDuration - 0.05 { seek(edit.trimStart) }
        player.play()
        playing = true
    }

    func step(_ seconds: Double) {
        if playing { togglePlay() }
        seek(playhead + seconds)
    }

    // MARK: Editing commands

    var selectionOrAround: TimeSpan {
        if let s = selection, s.length > 0.05 { return s }
        return TimeSpan(max(0, playhead - 1), min(edit.duration, playhead + 2))
    }

    func trimStartHere() { change { $0.trimStart = min(playhead, $0.trimEnd - 0.1) } }
    func trimEndHere() { change { $0.trimEnd = max(playhead, $0.trimStart + 0.1) } }

    func cutSelection() {
        guard let s = selection, s.length > 0.02 else { return }
        change { $0.cut(s) }
        selection = nil
        seek(s.end)
    }

    func restoreCut(_ c: TimeSpan) { change { $0.cuts.removeAll { $0 == c } } }

    func zoomSelection() {
        let span = selectionOrAround
        var z = ZoomSegment(span: span, level: edit.autoZoomLevel, follow: track != nil)
        if track == nil { z.follow = false }
        change { e in
            e.zooms.removeAll { $0.automatic && $0.span.overlaps(span) }
            e.zooms.append(z)
            e.zooms.sort { $0.span.start < $1.span.start }
        }
        selectedZoom = z.id
        selection = nil
    }

    func setSpeed(_ f: Double) {
        let span = selectionOrAround
        change { $0.setSpeed(f, for: span) }
        selectedSpeed = edit.speeds.first { $0.span == span }?.id
    }

    func updateZoom(_ id: UUID, key: String? = nil, _ body: (inout ZoomSegment) -> Void) {
        change(key.map { $0 + id.uuidString }) { e in
            guard let i = e.zooms.firstIndex(where: { $0.id == id }) else { return }
            body(&e.zooms[i])
            e.zooms[i].automatic = false
        }
    }

    func deleteSelected() {
        if let id = selectedZoom { change { $0.zooms.removeAll { $0.id == id } }; return }
        if let id = selectedSpeed { change { $0.speeds.removeAll { $0.id == id } }; return }
        cutSelection()
    }

    /// Sets the zoom target (or crop) from a click on the preview, in fractions of the recording.
    func placeZoomTarget(x: Double, y: Double) {
        guard let id = selectedZoom else { return }
        updateZoom(id) { $0.follow = false; $0.x = x; $0.y = y }
        placingZoomTarget = false
    }

    // MARK: Output

    func still() async -> CGImage? {
        guard let built else { return nil }
        return try? await VideoComposer.still(built, at: edit.outputTime(source: playhead) ?? 0)
    }

    func exportURL() -> URL {
        FileNaming.uniqueURL(folder: url.deletingLastPathComponent(), name: url.deletingPathExtension().lastPathComponent + " (edited)",
                             ext: format.rawValue)
    }

    func export(encoding: Encoding, gif: GIFOptions, to target: URL? = nil) async throws -> URL {
        guard let built else { throw RecorderError.message(L("The recording isn't ready yet.")) }
        let target = target ?? exportURL()
        let job = VideoExporter()
        exporter = job
        await MainActor.run { exportProgress = 0 }
        defer { DispatchQueue.main.async { self.exportProgress = nil; self.exporter = nil } }
        let report: (Double) -> Void = { p in DispatchQueue.main.async { self.exportProgress = p } }
        if format == .gif {
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent("gw-export-\(UUID().uuidString).mov")
            defer { try? FileManager.default.removeItem(at: temp) }
            try await job.export(built, duration: edit.outputDuration, to: temp, encoding: encoding, container: .mov) { report($0 * 0.5) }
            try await PostRecording.gif(from: temp, to: target, options: gif) { report(0.5 + $0 * 0.5) }
        } else {
            try await job.export(built, duration: edit.outputDuration, to: target, encoding: encoding,
                                 container: format == .mov ? .mov : .mp4, progress: report)
        }
        return target
    }

    func cancelExport() { exporter?.cancel() }
}

// MARK: - Window

final class RecordingEditorWindowController: NSObject, NSWindowDelegate {
    private static var open: [RecordingEditorWindowController] = []
    let model: RecordingEditorModel
    private(set) weak var app: AppController?
    private var window: NSWindow?

    init(model: RecordingEditorModel, app: AppController?) {
        self.model = model
        self.app = app
    }

    /// Videos only (a GIF or a sound recording has nothing to zoom).
    static func canEdit(_ url: URL) -> Bool { ["mov", "mp4", "m4v"].contains(url.pathExtension.lowercased()) }

    @discardableResult
    static func open(_ url: URL, app: AppController?) -> RecordingEditorWindowController {
        if let existing = open.first(where: { $0.model.url == url }) { existing.show(); return existing }
        let model = RecordingEditorModel(url: url, store: app?.recordingData)
        let c = RecordingEditorWindowController(model: model, app: app)
        open.append(c)
        Task { await model.load() }
        c.show()
        return c
    }

    func show() {
        if System.selfTest { return System.record("recording editor \(model.url.lastPathComponent)") }
        if window == nil {
            let w = RecordingEditorWindow(contentRect: CGRect(x: 0, y: 0, width: 1180, height: 780),
                                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            w.title = model.url.lastPathComponent
            w.representedURL = model.url
            w.minSize = CGSize(width: 920, height: 640)
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.controller = self
            w.contentView = NSHostingView(rootView: RecordingEditorView(model: model, controller: self))
            w.setFrameAutosaveName("RecordingEditor")
            if !w.setFrameUsingName("RecordingEditor") { w.center() }
            window = w
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        model.player.pause()
        model.cancelExport()
        Self.open.removeAll { $0 === self }
    }

    // MARK: Actions

    func copyFrame() {
        Task { @MainActor in
            guard let img = await model.still() else { return }
            app?.afterCapture.handle(img, scale: model.composer?.pixelScale ?? 2, appName: nil)
        }
    }

    func editFrame() {
        Task { @MainActor in
            guard let img = await model.still() else { return }
            EditorWindowController.open(image: img, scale: model.composer?.pixelScale ?? 2, source: nil, app: app)
        }
    }

    func grabTextFromFrame() {
        Task { @MainActor in
            guard let img = await model.still() else { return }
            app?.textGrab.handle(img)
        }
    }

    func export() {
        guard let app else { return }
        let s = app.model.settings
        Task { @MainActor in
            do {
                let out = try await model.export(encoding: s.encoding, gif: s.gif)
                app.recordingExported(out)
            } catch is CancellationError {
            } catch {
                System.play(.failed)
                Toast.show(ToastContent(symbol: "exclamationmark.triangle", title: L("Couldn't export the recording"),
                                        detail: error.localizedDescription, isError: true), seconds: 10)
            }
        }
    }

    /// Keys while no text field has focus.
    func key(_ e: NSEvent) -> Bool {
        let cmd = e.modifierFlags.contains(.command), shift = e.modifierFlags.contains(.shift)
        let ch = e.charactersIgnoringModifiers?.lowercased() ?? ""
        let frame = 1.0 / Double(model.composer?.fps ?? 30)
        switch (ch, cmd) {
        case (" ", false): model.togglePlay()
        case ("z", true): shift ? model.redoLast() : model.undoLast()
        case ("c", true): copyFrame()
        case ("e", true): export()
        case ("z", false): model.zoomSelection()
        case ("[", false): model.trimStartHere()
        case ("]", false): model.trimEndHere()
        case ("i", false): model.selection = TimeSpan(model.playhead, max(model.playhead, model.selection?.end ?? model.playhead + 2))
        case ("o", false): model.selection = TimeSpan(min(model.playhead, model.selection?.start ?? model.playhead - 2), model.playhead)
        default:
            switch e.keyCode {
            case 123: model.step(shift ? -1 : -frame)
            case 124: model.step(shift ? 1 : frame)
            case 51, 117: model.deleteSelected()
            case 53:
                model.selection = nil; model.selectedZoom = nil; model.selectedSpeed = nil
                model.cropping = false; model.placingZoomTarget = false
            default: return false
            }
        }
        return true
    }
}

private final class RecordingEditorWindow: NSWindow {
    weak var controller: RecordingEditorWindowController?
    override func keyDown(with event: NSEvent) {
        if firstResponder is NSText { return super.keyDown(with: event) }
        if controller?.key(event) != true { super.keyDown(with: event) }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), !(firstResponder is NSText), controller?.key(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

// MARK: - Views

struct RecordingEditorView: View {
    @ObservedObject var model: RecordingEditorModel
    let controller: RecordingEditorWindowController

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                PreviewArea(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black.opacity(0.85))
                Divider()
                ScrollView { RecordingSidebar(model: model, controller: controller).padding(14) }
                    .frame(width: 290)
            }
            Divider()
            TransportBar(model: model, controller: controller).padding(.horizontal, 12).padding(.vertical, 8)
            TimelineView(model: model).frame(height: 132).padding(.horizontal, 12).padding(.bottom, 10)
        }
        .overlay(alignment: .top) {
            if let f = model.failure {
                Text(f).padding(8).background(.red.opacity(0.85), in: RoundedRectangle(cornerRadius: 6)).foregroundStyle(.white).padding()
            }
        }
    }
}

/// The video as it will be exported, with click-to-place for a zoom target and drag-to-crop.
private struct PreviewArea: View {
    @ObservedObject var model: RecordingEditorModel

    var body: some View {
        GeometryReader { geo in
            let size = model.built?.renderSize ?? CGSize(width: 16, height: 9)
            let fit = min(geo.size.width / max(1, size.width), geo.size.height / max(1, size.height))
            let shown = CGSize(width: size.width * fit, height: size.height * fit)
            ZStack {
                if model.cropping, let c = model.composer {
                    // Cropping works on the whole recording.
                    let pfit = min(geo.size.width / c.pixels.width, geo.size.height / c.pixels.height)
                    let psize = CGSize(width: c.pixels.width * pfit, height: c.pixels.height * pfit)
                    CropOverlay(model: model, size: psize).frame(width: psize.width, height: psize.height)
                } else {
                    PlayerLayerView(player: model.player).frame(width: shown.width, height: shown.height)
                    if model.placingZoomTarget {
                        Color.white.opacity(0.001).frame(width: shown.width, height: shown.height)
                            .onTapGesture(coordinateSpace: .local) { p in
                                placeTarget(p, shown: shown)
                            }
                            .overlay(alignment: .top) {
                                Text(L("Click where the zoom should look")).font(.callout).padding(6)
                                    .background(.black.opacity(0.7), in: Capsule()).foregroundStyle(.white).padding(8)
                            }
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    /// From a click on the finished picture back to fractions of the recording (through background and crop).
    private func placeTarget(_ p: CGPoint, shown: CGSize) {
        guard let c = model.composer else { return }
        let (canvas, content, _) = c.layout(model.edit)
        let k = canvas.width / max(1, shown.width)
        let px = CGPoint(x: p.x * k, y: p.y * k)
        let fx = (px.x - content.minX) / content.width, fy = (px.y - content.minY) / content.height
        let crop = model.edit.crop ?? [0, 0, 1, 1]
        model.placeZoomTarget(x: min(1, max(0, crop[0] + fx * crop[2])), y: min(1, max(0, crop[1] + fy * crop[3])))
    }
}

private struct CropOverlay: View {
    @ObservedObject var model: RecordingEditorModel
    let size: CGSize
    @State private var still: CGImage?
    @State private var drag: CGRect?

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let still { Image(decorative: still, scale: 1).resizable() } else { Color.gray.opacity(0.3) }
            let r = drag ?? current
            Path { p in p.addRect(CGRect(origin: .zero, size: size)); p.addRect(r) }
                .fill(Color.black.opacity(0.5), style: FillStyle(eoFill: true))
            Rectangle().stroke(Color.white, lineWidth: 1.5).frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY)
            Text(L("Drag to choose the part to keep · Esc when done")).font(.callout).padding(6)
                .background(.black.opacity(0.7), in: Capsule()).foregroundStyle(.white).padding(8)
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 3).onChanged { v in
            drag = CGRect(x: min(v.startLocation.x, v.location.x), y: min(v.startLocation.y, v.location.y),
                          width: abs(v.location.x - v.startLocation.x), height: abs(v.location.y - v.startLocation.y))
                .intersection(CGRect(origin: .zero, size: size))
        }.onEnded { _ in
            guard let d = drag, d.width > 20, d.height > 20 else { drag = nil; return }
            model.change { $0.crop = [d.minX / size.width, d.minY / size.height, d.width / size.width, d.height / size.height] }
            drag = nil
        })
        .task {
            guard let c = model.composer else { return }
            let gen = AVAssetImageGenerator(asset: c.asset)
            gen.maximumSize = CGSize(width: 1600, height: 1600)
            still = try? await gen.image(at: CMTime(seconds: model.playhead, preferredTimescale: 600)).image
        }
    }

    private var current: CGRect {
        let c = model.edit.crop ?? [0, 0, 1, 1]
        return CGRect(x: c[0] * size.width, y: c[1] * size.height, width: c[2] * size.width, height: c[3] * size.height)
    }
}

struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        v.wantsLayer = true
        let l = AVPlayerLayer(player: player)
        l.videoGravity = .resizeAspect
        v.layer = l
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

private struct TransportBar: View {
    @ObservedObject var model: RecordingEditorModel
    let controller: RecordingEditorWindowController

    var body: some View {
        HStack(spacing: 8) {
            Button { model.togglePlay() } label: { Image(systemName: model.playing ? "pause.fill" : "play.fill").frame(width: 18) }
                .help(L("Play or pause (Space)"))
            Text("\(formatClock(model.playhead)) / \(formatClock(model.edit.duration))").monospacedDigit().font(.callout)
            Text(String(format: L("Finished: %@"), formatClock(model.edit.outputDuration))).font(.callout).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Button(L("Trim Start")) { model.trimStartHere() }.help(L("Start the video at the playhead ([)"))
            Button(L("Trim End")) { model.trimEndHere() }.help(L("End the video at the playhead (])"))
            Button(L("Cut")) { model.cutSelection() }.disabled((model.selection?.length ?? 0) < 0.02)
                .help(L("Remove the stretch chosen on the ruler (⌫)"))
            Button(L("Zoom")) { model.zoomSelection() }.help(L("Zoom in on the chosen stretch, or around the playhead (Z)"))
            Menu(L("Speed")) {
                ForEach(RecordingEdit.speedChoices, id: \.self) { f in Button(speedLabel(f)) { model.setSpeed(f) } }
                Divider()
                Button(L("Normal Speed")) { model.setSpeed(1) }
            }.fixedSize().help(L("Speed up or slow down the chosen stretch, or around the playhead"))
            Divider().frame(height: 18)
            Button { model.undoLast() } label: { Image(systemName: "arrow.uturn.backward") }.disabled(!model.canUndo).help(L("Undo (⌘Z)"))
            Button { model.redoLast() } label: { Image(systemName: "arrow.uturn.forward") }.disabled(!model.canRedo).help(L("Redo (⇧⌘Z)"))
        }
        .controlSize(.regular)
    }
}

func speedLabel(_ f: Double) -> String {
    f == f.rounded() ? "\(Int(f))×" : String(format: "%g×", f)
}

func formatClock(_ s: Double) -> String {
    let t = max(0, s)
    let m = Int(t) / 60, sec = t - Double(m * 60)
    return String(format: "%d:%04.1f", m, sec)
}

/// Ruler (drag to choose a stretch), picture strip with trim handles and cuts, zoom lane and speed lane.
private struct TimelineView: View {
    @ObservedObject var model: RecordingEditorModel
    @State private var dragTrim: Int? // 0 start, 1 end

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let d = max(0.001, model.edit.duration)
            let x = { (t: Double) in CGFloat(t / d) * w }
            let t = { (x: CGFloat) in min(d, max(0, Double(x / w) * d)) }
            VStack(spacing: 4) {
                // Ruler
                ZStack(alignment: .topLeading) {
                    Rectangle().fill(Color.secondary.opacity(0.12))
                    if let s = model.selection {
                        Rectangle().fill(Color.accentColor.opacity(0.35)).frame(width: max(1, x(s.end) - x(s.start))).offset(x: x(s.start))
                    }
                    // Labels that would run off the end are left out.
                    ForEach(Array(stride(from: 0.0, through: d, by: tick(d))).filter { x($0) < w - 28 }, id: \.self) { tt in
                        Text(formatClock(tt).replacingOccurrences(of: ".0", with: "")).font(.system(size: 9)).foregroundStyle(.secondary)
                            .offset(x: x(tt) + 2)
                    }
                }
                .frame(height: 18)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    let a = t(v.startLocation.x), b = t(v.location.x)
                    model.selection = abs(b - a) > 0.02 ? TimeSpan(a, b) : nil
                    model.selectedZoom = nil; model.selectedSpeed = nil
                    model.seek(b)
                })
                .help(L("Drag to choose a stretch; then Cut, Zoom or Speed"))

                // Picture strip
                ZStack(alignment: .topLeading) {
                    HStack(spacing: 0) {
                        ForEach(Array(model.thumbnails.enumerated()), id: \.offset) { _, img in
                            Image(decorative: img, scale: 1).resizable().aspectRatio(contentMode: .fill)
                                .frame(width: w / CGFloat(max(1, model.thumbnails.count)), height: 52).clipped()
                        }
                    }
                    .frame(width: w, height: 52, alignment: .leading)
                    .background(Color.secondary.opacity(0.2))
                    // Outside the trim: dimmed.
                    Rectangle().fill(Color.black.opacity(0.6)).frame(width: x(model.edit.trimStart), height: 52)
                    Rectangle().fill(Color.black.opacity(0.6)).frame(width: max(0, w - x(model.edit.trimEnd)), height: 52).offset(x: x(model.edit.trimEnd))
                    ForEach(model.edit.cuts, id: \.self) { c in
                        Rectangle().fill(Color.red.opacity(0.55)).frame(width: max(2, x(c.end) - x(c.start)), height: 52).offset(x: x(c.start))
                            .overlay(Image(systemName: "scissors").foregroundStyle(.white).offset(x: x(c.start)), alignment: .leading)
                            .contextMenu { Button(L("Put Back")) { model.restoreCut(c) } }
                            .help(L("Cut out. Right-click to put it back."))
                    }
                    ForEach([0, 1], id: \.self) { i in
                        let tx = x(i == 0 ? model.edit.trimStart : model.edit.trimEnd)
                        RoundedRectangle(cornerRadius: 2).fill(Color.yellow).frame(width: 6, height: 52).offset(x: tx - 3)
                            .gesture(DragGesture().onChanged { v in
                                let nt = t(v.location.x + tx - 3)
                                dragTrim = i
                                model.seek(nt)
                            }.onEnded { _ in
                                if dragTrim == 0 { model.trimStartHere() } else { model.trimEndHere() }
                                dragTrim = nil
                            })
                            .help(i == 0 ? L("Drag to trim the start") : L("Drag to trim the end"))
                    }
                }
                .frame(height: 52)
                .contentShape(Rectangle())
                .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { v in if dragTrim == nil { model.seek(t(v.location.x)) } })

                lane(L("Zoom"), items: model.edit.zooms.map { ($0.id, $0.span, $0.automatic ? L("Auto") : String(format: "%g×", $0.level)) },
                     colour: .blue, selected: model.selectedZoom, x: x) { id in
                    model.selectedZoom = id; model.selectedSpeed = nil
                    if let z = model.edit.zooms.first(where: { $0.id == id }) { model.seek(z.span.start + min(0.7, z.span.length / 2)) }
                }
                lane(L("Speed"), items: model.edit.speeds.map { ($0.id, $0.span, speedLabel($0.factor)) },
                     colour: .orange, selected: model.selectedSpeed, x: x) { id in model.selectedSpeed = id; model.selectedZoom = nil }
            }
            .overlay(alignment: .topLeading) {
                Rectangle().fill(Color.red).frame(width: 2).offset(x: x(model.playhead) - 1).allowsHitTesting(false)
            }
        }
    }

    private func tick(_ d: Double) -> Double {
        for s in [1.0, 2, 5, 10, 15, 30, 60, 120, 300, 600] where d / s <= 12 { return s }
        return 1200
    }

    private func lane(_ title: String, items: [(UUID, TimeSpan, String)], colour: Color, selected: UUID?,
                      x: @escaping (Double) -> CGFloat, tap: @escaping (UUID) -> Void) -> some View {
        ZStack(alignment: .topLeading) {
            Rectangle().fill(Color.secondary.opacity(0.08))
            Text(title).font(.system(size: 9)).foregroundStyle(.secondary).padding(.leading, 2)
            ForEach(items, id: \.0) { id, span, label in
                RoundedRectangle(cornerRadius: 4)
                    .fill(colour.opacity(id == selected ? 0.95 : 0.55))
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(id == selected ? Color.white : .clear, lineWidth: 1.5))
                    .overlay(Text(label).font(.system(size: 9, weight: .semibold)).foregroundStyle(.white).lineLimit(1).padding(.horizontal, 3), alignment: .leading)
                    .frame(width: max(6, x(span.end) - x(span.start)), height: 18)
                    .offset(x: x(span.start))
                    .onTapGesture { tap(id) }
            }
        }
        .frame(height: 18)
        .clipped()
    }
}

private struct RecordingSidebar: View {
    @ObservedObject var model: RecordingEditorModel
    let controller: RecordingEditorWindowController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let id = model.selectedZoom, let z = model.edit.zooms.first(where: { $0.id == id }) {
                group(L("Selected Zoom")) {
                    HStack {
                        Text(String(format: "%.2g×", z.level)).monospacedDigit().frame(width: 34, alignment: .leading)
                        Slider(value: Binding(get: { z.level }, set: { v in model.updateZoom(id, key: "level") { $0.level = (v * 4).rounded() / 4 } }), in: 1.25...4)
                    }
                    Picker(L("Looks at"), selection: Binding(get: { z.follow }, set: { v in model.updateZoom(id) { $0.follow = v } })) {
                        Text(L("The pointer")).tag(true).disabled(model.track == nil)
                        Text(L("A fixed place")).tag(false)
                    }
                    if !z.follow { Button(L("Choose the Place…")) { model.placingZoomTarget = true } }
                    HStack {
                        Button(L("Use the Chosen Stretch")) { if let s = model.selection { model.updateZoom(id) { $0.span = s } } }
                            .disabled(model.selection == nil)
                        Button(L("Delete")) { model.deleteSelected() }
                    }
                }
            } else if let id = model.selectedSpeed, let s = model.edit.speeds.first(where: { $0.id == id }) {
                group(L("Selected Speed")) {
                    Picker(L("Speed"), selection: Binding(get: { s.factor }, set: { v in model.change { $0.setSpeed(v, for: s.span) } })) {
                        ForEach(RecordingEdit.speedChoices, id: \.self) { Text(speedLabel($0)).tag($0) }
                    }
                    Button(L("Delete")) { model.deleteSelected() }
                }
            }
            group(L("Zoom on Clicks")) {
                Toggle(L("Zoom in automatically where you clicked"), isOn: Binding(get: { model.edit.autoZoom }, set: { v in
                    model.change { $0.autoZoom = v; $0.makeAutomaticZooms(from: model.track) }
                })).disabled(model.track == nil)
                if model.track == nil {
                    Text(L("Only for recordings made with this app: it notes the clicks while recording.")).font(.caption).foregroundStyle(.secondary)
                } else {
                    Picker(L("How far"), selection: Binding(get: { model.edit.autoZoomLevel }, set: { v in
                        model.change { $0.autoZoomLevel = v; $0.makeAutomaticZooms(from: model.track) }
                    })) {
                        ForEach([1.5, 2.0, 2.5, 3.0], id: \.self) { Text(String(format: "%g×", $0)).tag($0) }
                    }
                    let n = model.track?.clicks.count ?? 0
                    Text(n == 1 ? L("1 click noted") : String(format: L("%d clicks noted"), n)).font(.caption).foregroundStyle(.secondary)
                }
            }
            group(L("Background")) {
                Toggle(L("Show on a background"), isOn: Binding(get: { model.edit.backdrop.enabled }, set: { v in model.change { $0.backdrop.enabled = v } }))
                if model.edit.backdrop.enabled {
                    Picker(L("Fill"), selection: Binding(get: { model.edit.backdrop.fill == .transparent ? .gradient : model.edit.backdrop.fill },
                                                         set: { v in model.change { $0.backdrop.fill = v } })) {
                        Text(L("Gradient")).tag(Backdrop.Fill.gradient)
                        Text(L("One colour")).tag(Backdrop.Fill.solid)
                        Text(L("Matches the video")).tag(Backdrop.Fill.matched)
                    }
                    if model.edit.backdrop.fill != .matched {
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(28)), count: 8), spacing: 6) {
                            ForEach(Backdrop.gradients, id: \.0) { name, a, b in
                                Circle().fill(LinearGradient(colors: [Color(nsColor: a.nsColor), Color(nsColor: b.nsColor)], startPoint: .topLeading, endPoint: .bottomTrailing))
                                    .frame(width: 24, height: 24).help(name)
                                    .onTapGesture { model.change { $0.backdrop.from = a; $0.backdrop.to = b } }
                            }
                        }
                    }
                    slider(L("Padding"), \.padding, 0...160)
                    slider(L("Corners"), \.cornerRadius, 0...40)
                    slider(L("Shadow"), \.shadow, 0...60)
                    Picker(L("Size"), selection: Binding(get: { model.edit.backdrop.ratio }, set: { v in model.change { $0.backdrop.ratio = v } })) {
                        ForEach(Backdrop.Ratio.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                }
            }
            group(L("Crop")) {
                HStack {
                    Button(model.cropping ? L("Done") : L("Crop…")) { model.cropping.toggle() }
                    Button(L("Reset")) { model.change { $0.crop = nil } }.disabled(model.edit.crop == nil)
                }
            }
            group(L("Sound")) {
                Toggle(L("Mute"), isOn: Binding(get: { model.edit.muted }, set: { v in model.change { $0.muted = v } }))
                HStack {
                    Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                    Slider(value: Binding(get: { model.edit.volume }, set: { v in model.change("volume") { $0.volume = v } }), in: 0...2)
                    Text("\(Int(model.edit.volume * 100))%").monospacedDigit().frame(width: 40)
                }.disabled(model.edit.muted)
            }
            group(L("This Frame")) {
                HStack {
                    Button(L("Copy")) { controller.copyFrame() }.help(L("Copy and save this frame like a screenshot (⌘C)"))
                    Button(L("Edit")) { controller.editFrame() }
                    Button(L("Grab Text")) { controller.grabTextFromFrame() }
                }
            }
            group(L("Export")) {
                Picker(L("File type"), selection: $model.format) {
                    ForEach(RecordingEditorModel.ExportFormat.allCases, id: \.self) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented)
                if let p = model.exportProgress {
                    HStack {
                        ProgressView(value: p)
                        Button(L("Cancel")) { model.cancelExport() }
                    }
                } else {
                    Button(L("Export…")) { controller.export() }.keyboardShortcut("e", modifiers: .command).buttonStyle(.borderedProminent)
                }
                Text(L("A new file is written next to the recording; the recording itself is kept as it is.")).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func group<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            content()
        }
    }

    private func slider(_ title: String, _ key: WritableKeyPath<Backdrop, Double>, _ range: ClosedRange<Double>) -> some View {
        HStack {
            Text(title).frame(width: 60, alignment: .leading)
            Slider(value: Binding(get: { model.edit.backdrop[keyPath: key] }, set: { v in model.change(title) { $0.backdrop[keyPath: key] = v.rounded() } }), in: range)
            Text("\(Int(model.edit.backdrop[keyPath: key]))").monospacedDigit().frame(width: 28)
        }
    }
}
