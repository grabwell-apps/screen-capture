import AVFoundation
import AppKit
import CaptureCore
import ScreenCaptureKit

/// Records an area of one screen straight into a small file. ScreenCaptureKit hands over a frame only when
/// something on screen changed, and the hardware encoder works to a quality target, so a mostly still screen
/// costs very little; no second compression pass is needed.
final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate {
    struct Options {
        var displayID: CGDirectDisplayID
        /// Area in the display's points, top-left origin; nil = whole display.
        var area: CGRect?
        var scale: CGFloat
        var encoding: Encoding
        var container: VideoContainer
        var systemAudio: Bool
        var microphone: Bool
        var showCursor: Bool
        var output: URL
        /// Sound only (an .m4a file): no picture is written.
        var audioOnly = false
        /// Our own windows that belong in the recording (camera bubble, clicks and keys, drawing).
        var includeWindows: [CGWindowID] = []
    }

    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var micInput: AVAssetWriterInput?
    private let queue = DispatchQueue(label: "recorder", qos: .userInitiated)
    private var sessionStarted = false
    private var lastVideoTime = CMTime.invalid
    private(set) var output: URL?
    private var audioOnly = false
    // Pause: while paused, nothing is written; afterwards every sample is moved earlier by the time spent paused,
    // so the file has no gap.
    private var paused = false
    private var pausedAt = CMTime.invalid
    private var pausedTotal = CMTime.zero
    /// Called on the main thread if the recording stops on its own (screen unplugged, permission withdrawn…), with
    /// the file of what was recorded until then, if any.
    var onFailure: (String, URL?) -> Void = { _, _ in }

    func start(_ o: Options) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == o.displayID }) else {
            throw RecorderError.message(L("That screen is no longer connected."))
        }
        let own = content.applications.filter { $0.processID == getpid() }
        let keep = content.windows.filter { o.includeWindows.contains($0.windowID) }
        let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: keep)
        audioOnly = o.audioOnly

        let areaPoints = o.area ?? CGRect(x: 0, y: 0, width: display.width, height: display.height)
        let size = o.encoding.outputSize(points: areaPoints.size, scale: o.scale)
        let config = SCStreamConfiguration()
        if o.area != nil { config.sourceRect = areaPoints }
        config.width = o.audioOnly ? 2 : size.width
        config.height = o.audioOnly ? 2 : size.height
        config.minimumFrameInterval = o.audioOnly ? CMTime(value: 1, timescale: 1) : CMTime(value: 1, timescale: CMTimeScale(o.encoding.fps))
        config.queueDepth = 6
        config.showsCursor = o.showCursor
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        if o.systemAudio {
            config.capturesAudio = true
            config.sampleRate = 48_000
            config.channelCount = 2
            config.excludesCurrentProcessAudio = true
        }
        if o.microphone, #available(macOS 15.0, *) {
            config.captureMicrophone = true
            config.microphoneCaptureDeviceID = AVCaptureDevice.default(for: .audio)?.uniqueID
        }

        try FileManager.default.createDirectory(at: o.output.deletingLastPathComponent(), withIntermediateDirectories: true)
        let writer = try AVAssetWriter(outputURL: o.output, fileType: o.audioOnly ? .m4a : VideoSettings.fileType(o.container))
        // MOV is written in pieces every 10 s, so a crash or power cut loses at most the last few seconds;
        // MP4 puts its index first, so it starts playing at once when shared.
        if o.container == .mov, !o.audioOnly { writer.movieFragmentInterval = CMTime(seconds: 10, preferredTimescale: 600) }
        if o.container == .mp4 || o.audioOnly { writer.shouldOptimizeForNetworkUse = true }
        let v = AVAssetWriterInput(mediaType: .video, outputSettings: VideoSettings.video(o.encoding, width: size.width, height: size.height))
        v.expectsMediaDataInRealTime = true
        if !o.audioOnly { writer.add(v) }
        if o.systemAudio {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: VideoSettings.audio())
            a.expectsMediaDataInRealTime = true
            writer.add(a)
            audioInput = a
        }
        if o.microphone, #available(macOS 15.0, *) {
            let m = AVAssetWriterInput(mediaType: .audio, outputSettings: VideoSettings.audio(channels: 1))
            m.expectsMediaDataInRealTime = true
            writer.add(m)
            micInput = m
        }
        guard writer.startWriting() else { throw writer.error ?? RecorderError.message(L("Couldn't start the video file.")) }
        self.writer = writer
        videoInput = o.audioOnly ? nil : v
        output = o.output

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        if o.systemAudio { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }
        if o.microphone, #available(macOS 15.0, *) { try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue) }
        try await stream.startCapture()
        self.stream = stream
    }

    /// Pauses or resumes. Returns false when there is nothing to pause.
    @discardableResult
    func setPaused(_ p: Bool) -> Bool {
        queue.sync {
            guard writer != nil, p != paused else { return false }
            let now = CMClockGetTime(CMClockGetHostTimeClock())
            if p { pausedAt = now } else if pausedAt.isValid { pausedTotal = pausedTotal + (now - pausedAt); pausedAt = .invalid }
            paused = p
            return true
        }
    }

    var isPaused: Bool { queue.sync { paused } }

    /// The same sample, moved earlier by `offset`.
    private func shifted(_ sb: CMSampleBuffer, by offset: CMTime) -> CMSampleBuffer? {
        guard offset > .zero else { return sb }
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(sb, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        var infos = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        CMSampleBufferGetSampleTimingInfoArray(sb, entryCount: count, arrayToFill: &infos, entriesNeededOut: &count)
        for i in infos.indices {
            infos[i].presentationTimeStamp = infos[i].presentationTimeStamp - offset
            if infos[i].decodeTimeStamp.isValid { infos[i].decodeTimeStamp = infos[i].decodeTimeStamp - offset }
        }
        var out: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sb, sampleTimingEntryCount: count, sampleTimingArray: &infos, sampleBufferOut: &out)
        return out
    }

    /// Stops and finishes the file. Returns its URL, or nil when nothing was recorded.
    func stop() async -> URL? {
        if let stream { try? await stream.stopCapture() }
        stream = nil
        return await finishFile()
    }

    private func finishFile() async -> URL? {
        guard let writer else { return nil }
        let (started, endTime): (Bool, CMTime) = queue.sync {
            // Stopped while paused: the file ends where the pause began.
            let now = (paused && pausedAt.isValid ? pausedAt : CMClockGetTime(CMClockGetHostTimeClock())) - pausedTotal
            return (sessionStarted, lastVideoTime.isValid ? max(now, lastVideoTime) : now)
        }
        self.writer = nil
        guard started else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: writer.outputURL)
            return nil
        }
        queue.sync {
            videoInput?.markAsFinished(); audioInput?.markAsFinished(); micInput?.markAsFinished()
        }
        // Holds the last picture until the moment Stop was pressed (the screen may have been still since).
        writer.endSession(atSourceTime: endTime)
        await writer.finishWriting()
        return writer.status == .completed ? writer.outputURL : nil
    }

    // MARK: SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let writer, writer.status == .writing, sb.isValid, !paused else { return }
        guard let sb = shifted(sb, by: pausedTotal) else { return }
        if audioOnly, type != .screen, !sessionStarted {
            writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sb))
            sessionStarted = true
        }
        switch type {
        case .screen:
            guard !audioOnly, let info = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
                  let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
            let t = CMSampleBufferGetPresentationTimeStamp(sb)
            if !sessionStarted {
                writer.startSession(atSourceTime: t)
                sessionStarted = true
            }
            if videoInput?.isReadyForMoreMediaData == true, videoInput?.append(sb) == true { lastVideoTime = t }
        case .audio:
            guard sessionStarted, audioInput?.isReadyForMoreMediaData == true else { return }
            audioInput?.append(sb)
        default:
            if #available(macOS 15.0, *), type == .microphone {
                guard sessionStarted, micInput?.isReadyForMoreMediaData == true else { return }
                micInput?.append(sb)
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            self.stream = nil
            let saved = await self.finishFile()
            self.onFailure(error.localizedDescription, saved)
        }
    }
}

enum RecorderError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let m) = self { return m }; return nil }
}

/// A thin outline around the area being recorded (left out of the recording itself), and the countdown before
/// it starts.
final class RecordingFrame {
    private var window: NSWindow?

    func show(around rect: CGRect) {
        if System.selfTest { return }
        let outset = rect.insetBy(dx: -4, dy: -4)
        let w = NSWindow(contentRect: outset, styleMask: .borderless, backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.ignoresMouseEvents = true
        w.level = .statusBar
        w.hasShadow = false
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        w.isReleasedWhenClosed = false
        w.contentView = FrameView()
        w.orderFrontRegardless()
        window = w
    }

    func hide() { window?.orderOut(nil); window = nil }

    /// Orange while paused.
    func setPaused(_ p: Bool) {
        (window?.contentView as? FrameView)?.paused = p
        window?.contentView?.needsDisplay = true
    }

    private final class FrameView: NSView {
        var paused = false
        override func draw(_ dirtyRect: NSRect) {
            let p = NSBezierPath(rect: bounds.insetBy(dx: 1.5, dy: 1.5))
            p.lineWidth = 2
            p.setLineDash([6, 4], count: 2, phase: 0)
            (paused ? NSColor.systemOrange : NSColor.systemRed).withAlphaComponent(0.9).setStroke()
            p.stroke()
        }
    }
}

/// 3, 2, 1 in the middle of the area. Pressing the record shortcut again during it cancels.
final class Countdown {
    private var window: NSWindow?
    private var timer: Timer?
    private(set) var running = false

    func run(seconds: Int, in rect: CGRect, done: @escaping () -> Void) {
        guard seconds > 0, !System.selfTest else { return done() }
        running = true
        let size: CGFloat = 140
        let frame = CGRect(x: rect.midX - size / 2, y: rect.midY - size / 2, width: size, height: size)
        let w = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.ignoresMouseEvents = true
        w.level = .screenSaver
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        w.isReleasedWhenClosed = false
        let label = NSTextField(labelWithString: "\(seconds)")
        label.font = .systemFont(ofSize: 72, weight: .semibold)
        label.textColor = .white
        label.alignment = .center
        let box = NSView(frame: CGRect(origin: .zero, size: frame.size))
        box.wantsLayer = true
        box.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.6).cgColor
        box.layer?.cornerRadius = 28
        label.frame = box.bounds.insetBy(dx: 0, dy: 26)
        box.addSubview(label)
        w.contentView = box
        w.orderFrontRegardless()
        window = w
        var left = seconds
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
            left -= 1
            if left <= 0 {
                t.invalidate()
                self?.close()
                // A moment for the countdown window to leave the screen before the first frame.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: done)
            } else {
                label.stringValue = "\(left)"
            }
        }
    }

    func cancel() { close() }

    private func close() {
        timer?.invalidate(); timer = nil
        window?.orderOut(nil); window = nil
        running = false
    }
}
