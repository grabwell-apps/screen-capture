import AppKit
import CaptureCore

/// Notes where the pointer is, and where and when it clicks, while recording, so the editor can zoom to clicks later.
/// Mouse positions and clicks need no permission; typing is only noted with the Accessibility permission.
final class RecordingTracker {
    private(set) var track: RecordingTrack
    /// The recorded area in global top-left points.
    private let area: (x: Double, y: Double, w: Double, h: Double)
    private let clock: () -> Double?
    private var timer: Timer?
    private var monitors: [Any] = []

    /// `clock` gives seconds into the recording, or nil while paused.
    init(areaGlobal: CGRect, clock: @escaping () -> Double?) {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        area = (Double(areaGlobal.minX), Double(top - areaGlobal.maxY), Double(areaGlobal.width), Double(areaGlobal.height))
        track = RecordingTrack(width: Double(areaGlobal.width), height: Double(areaGlobal.height))
        self.clock = clock
    }

    func start() {
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.sample() }
        // Keeps sampling while a menu is open.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
            self?.click(right: e.type == .rightMouseDown)
        } as Any)
        // Our own windows (drawing on the screen) see clicks locally.
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
            self?.click(right: e.type == .rightMouseDown); return e
        } as Any)
        if AXIsProcessTrusted() {
            monitors.append(NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] _ in
                guard let self, let t = clock() else { return }
                track.typing.append(t)
            } as Any)
        }
    }

    func stop() -> RecordingTrack {
        timer?.invalidate(); timer = nil
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors.removeAll()
        return track
    }

    private func here() -> (Double, Double)? {
        let p = NSEvent.mouseLocation
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return RecordingTrack.fraction(Double(p.x), Double(top - p.y), in: area)
    }

    private func sample() {
        guard let t = clock(), let (x, y) = here() else { return }
        if let last = track.pointer.last, abs(last.x - x) < 0.0005, abs(last.y - y) < 0.0005, t - last.t < 1 { return }
        track.pointer.append(.init(t: t, x: x, y: y))
    }

    private func click(right: Bool) {
        guard let t = clock(), let (x, y) = here() else { return }
        track.clicks.append(.init(t: t, x: x, y: y, right: right))
    }
}

/// Where each recording's track and edits are kept: the app's own data folder, one file per recording, found again
/// by the file's identity on the disk (so renaming or moving it within the disk keeps its edits) or its name.
struct RecordingDataStore {
    let folder: URL

    private static func identity(_ url: URL) -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let n = attrs[.systemFileNumber] as? NSNumber, let d = attrs[.systemNumber] as? NSNumber else { return nil }
        return "\(d.uint64Value)-\(n.uint64Value)"
    }

    private func file(for id: String) -> URL { folder.appendingPathComponent(id + ".json") }

    func load(_ url: URL) -> RecordingSidecar? {
        if let id = Self.identity(url), let d = try? Data(contentsOf: file(for: id)),
           let s = try? JSONDecoder().decode(RecordingSidecar.self, from: d) { return s }
        // Copied or restored elsewhere: match by name.
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for f in all where f.pathExtension == "json" {
            if let d = try? Data(contentsOf: f), let s = try? JSONDecoder().decode(RecordingSidecar.self, from: d),
               s.fileName == url.lastPathComponent { return s }
        }
        return nil
    }

    @discardableResult
    func save(_ sidecar: RecordingSidecar, for url: URL) -> Bool {
        guard let id = Self.identity(url), let d = try? JSONEncoder().encode(sidecar) else { return false }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (try? d.write(to: file(for: id), options: .atomic)) != nil
    }
}
