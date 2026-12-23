import AVFoundation
import AppKit
import CaptureCore
import CoreImage
import Network
import SwiftUI

/// Off-screen checks of the app layer. Uses a private pasteboard, a scratch settings domain and temporary folders;
/// shows nothing, plays nothing, opens nothing (System records instead).
enum SelfTest {
    private static var passed = 0, failed = 0

    static func check(_ ok: Bool, _ what: String) {
        if ok { passed += 1 } else { failed += 1; print("FAIL:", what) }
    }

    /// Lets main-thread work (saving, OCR callbacks) finish.
    static func wait(_ seconds: Double = 10, until: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !until() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    static func run() -> Bool {
        let pb = NSPasteboard(name: NSPasteboard.Name("app.grabwell.capture.selftest.\(getpid())"))
        System.pasteboard = pb
        defer { pb.releaseGlobally() }
        let suite = "app.grabwell.capture.selftest.\(getpid())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gwcapture-selftest-\(getpid())")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let model = AppModel(defaults: defaults)
        model.settings.screenshotFolder = tmp.appendingPathComponent("shots").path
        model.settings.recordingFolder = tmp.appendingPathComponent("recordings").path

        settingsChecks(model, defaults: defaults)
        clipboardChecks(pb)
        afterCaptureChecks(model, pb: pb, tmp: tmp)
        textChecks(model, pb: pb)
        videoChecks(tmp: tmp)
        controllerChecks(model, tmp: tmp)
        captureExtrasChecks(model, pb: pb, tmp: tmp)
        editorChecks(model, pb: pb, tmp: tmp)
        beautifyRedactChecks(model, pb: pb, tmp: tmp)
        toolsChecks(model, pb: pb, tmp: tmp)
        recordingChecks(model, tmp: tmp)
        recordingEditorChecks(model, tmp: tmp)
        textExtrasChecks(model, pb: pb, tmp: tmp)
        uploadChecks(model, pb: pb, tmp: tmp)

        print("Self-test: \(passed) passed, \(failed) failed")
        return failed == 0
    }

    // MARK: Pictures for the tests

    static func testImage(width: Int = 400, height: Int = 200, text: String? = nil, color: NSColor = .white) -> CGImage {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        CGRect(x: 0, y: 0, width: width, height: height).fill()
        if let text {
            (text as NSString).draw(in: CGRect(x: 20, y: 20, width: width - 40, height: height - 40),
                                    withAttributes: [.font: NSFont.systemFont(ofSize: 28), .foregroundColor: NSColor.black])
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage!
    }

    static func qrImage(_ payload: String) -> CGImage {
        let f = CIFilter(name: "CIQRCodeGenerator")!
        f.setValue(Data(payload.utf8), forKey: "inputMessage")
        let out = f.outputImage!.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let padded = out.composited(over: CIImage(color: .white).cropped(to: out.extent.insetBy(dx: -40, dy: -40)))
        return CIContext().createCGImage(padded, from: padded.extent)!
    }

    // MARK: Checks

    static func settingsChecks(_ model: AppModel, defaults: UserDefaults) {
        model.settings.previewSeconds = 7
        let reread = AppModel(defaults: defaults)
        check(reread.settings.previewSeconds == 7, "settings are saved and read back")
        check(reread.settings.shortcut(.captureRegion)?.display == "⌃⇧4", "default region shortcut ⌃⇧4")
    }

    static func clipboardChecks(_ pb: NSPasteboard) {
        let img = testImage()
        check(Clipboard.copyImage(img), "copyImage reports success")
        let png = pb.data(forType: .png)
        check(png.flatMap { NSBitmapImageRep(data: $0) }?.pixelsWide == 400, "clipboard PNG has the picture (400 px wide)")
        check(pb.data(forType: .tiff) != nil, "clipboard also offers TIFF")
        check(Clipboard.copyText("hello"), "copyText reports success")
        check(pb.string(forType: .string) == "hello", "clipboard text reads back")
    }

    static func afterCaptureChecks(_ model: AppModel, pb: NSPasteboard, tmp: URL) {
        let after = AfterCapture(model: model, scratchFolder: tmp.appendingPathComponent("scratch"))
        let img = testImage(width: 600, height: 300)

        // Default: picture on the clipboard at once, PNG file saved, shutter sound, preview.
        System.resetRecorded()
        pb.clearContents()
        var outcome: AfterCapture.Outcome?
        after.handle(img, scale: 2, appName: "Safari") { outcome = $0 }
        check(pb.data(forType: .png) != nil, "picture is on the clipboard before the file is written")
        wait { outcome != nil }
        check(outcome?.copied == true, "copied")
        if let f = outcome?.file {
            check(f.pathExtension == "png" && f.lastPathComponent.hasPrefix("Screenshot "), "file name and type: \(f.lastPathComponent)")
            let props = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithURL(f as CFURL, nil)!, 0, nil) as? [CFString: Any]
            check((props?[kCGImagePropertyDPIWidth] as? Double) == 144, "Retina capture saved at 144 dpi")
        } else { check(false, "file saved") }
        check(System.recorded.contains("sound shutter"), "shutter sound")
        check(System.recorded.contains("toast Copied and saved"), "preview says Copied and saved")

        // File on the clipboard.
        model.settings.clipboardContent = .file
        outcome = nil
        after.handle(img, scale: 2, appName: nil) { outcome = $0 }
        wait { outcome != nil }
        let fileOnBoard = pb.readObjects(forClasses: [NSURL.self])?.first as? URL
        check(fileOnBoard != nil && fileOnBoard == outcome?.file, "clipboard holds the saved file")

        // Both, not saving: the file goes to the scratch folder, the picture is there too.
        model.settings.clipboardContent = .both
        model.settings.saveScreenshot = false
        outcome = nil
        after.handle(img, scale: 2, appName: nil) { outcome = $0 }
        wait { outcome != nil }
        check(outcome?.file?.path.contains("scratch") == true, "file for the clipboard goes to the scratch folder when saving is off")
        check(pb.data(forType: .png) != nil && pb.string(forType: .fileURL) != nil, "both: picture and file on the clipboard")

        // JPEG at point size.
        model.settings.clipboardContent = .image
        model.settings.saveScreenshot = true
        model.settings.imageFormat = .jpeg
        model.settings.saveAtPointSize = true
        outcome = nil
        after.handle(img, scale: 2, appName: nil) { outcome = $0 }
        wait { outcome != nil }
        let jpeg = outcome?.file.flatMap { NSImage(contentsOf: $0) }
        check(outcome?.file?.pathExtension == "jpg" && jpeg?.representations.first?.pixelsWide == 300, "JPEG at point size is half the pixels")

        // Saving fails (folder is a file): the user is told.
        let blocker = tmp.appendingPathComponent("not-a-folder")
        FileManager.default.createFile(atPath: blocker.path, contents: Data())
        model.settings.screenshotFolder = blocker.path
        model.settings.imageFormat = .png
        model.settings.saveAtPointSize = false
        System.resetRecorded()
        outcome = nil
        after.handle(img, scale: 1, appName: nil) { outcome = $0 }
        wait { outcome != nil }
        check(outcome?.error != nil && System.recorded.contains("toast Something went wrong"), "a failed save is reported")
        check(outcome?.copied == true, "the clipboard still gets the picture when saving fails")
        model.settings.screenshotFolder = tmp.appendingPathComponent("shots").path
    }

    static func textChecks(_ model: AppModel, pb: NSPasteboard) {
        let grab = TextGrab(model: model)
        var copied: String?? = .none
        let started = Date()
        _ = try? TextRecognizer.recognize(testImage(width: 64, height: 32), languages: [], readCodes: false)   // first use can be slow
        if Date().timeIntervalSince(started) > 2 { print(String(format: "(text recognition took %.0f s to prepare)", Date().timeIntervalSince(started))) }
        grab.handle(testImage(width: 700, height: 160, text: "Grabwell reads this line\nand this second one")) { copied = .some($0) }
        wait(20) { copied != nil }
        let text = (copied ?? nil) ?? ""
        check(text.contains("Grabwell reads this line") && text.contains("second one"), "OCR read the text: \(text.debugDescription)")
        check(pb.string(forType: .string) == text, "OCR text is on the clipboard")
        check(text.contains("\n"), "line break kept")

        // Nothing to read: clipboard unchanged, user told.
        Clipboard.copyText("before")
        System.resetRecorded()
        copied = .none
        grab.handle(testImage(width: 300, height: 200)) { copied = .some($0) }
        wait(20) { copied != nil }
        check((copied ?? "x") == nil && pb.string(forType: .string) == "before", "blank area leaves the clipboard alone")
        check(System.recorded.contains("toast No text found"), "blank area says No text found")

        // QR code.
        copied = .none
        grab.handle(qrImage("https://example.org/grabwell")) { copied = .some($0) }
        wait(20) { copied != nil }
        check((copied ?? nil) == "https://example.org/grabwell", "QR code contents copied: \(String(describing: copied ?? nil))")
    }

    static func videoChecks(tmp: URL) {
        for codec in VideoCodec.allCases {
            let url = tmp.appendingPathComponent("synthetic-\(codec.rawValue).mp4")
            let ok = writeSynthetic(url, encoding: Encoding(codec: codec, quality: 0.65, fps: 30, retina: false))
            check(ok, "synthetic \(codec) video written")
            let asset = AVURLAsset(url: url)
            var fourCC: FourCharCode = 0
            var duration = 0.0
            let sem = DispatchSemaphore(value: 0)
            Task {
                if let t = try? await asset.loadTracks(withMediaType: .video).first,
                   let d = try? await t.load(.formatDescriptions).first { fourCC = CMFormatDescriptionGetMediaSubType(d) }
                duration = (try? await asset.load(.duration).seconds) ?? 0
                sem.signal()
            }
            sem.wait()
            let expected: FourCharCode = codec == .hevc ? 0x6876_6331 /* hvc1 */ : 0x6176_6331 /* avc1 */
            check(fourCC == expected, "\(codec) track codec")
            check(abs(duration - 2) < 0.2, "\(codec) duration ≈ 2 s (\(duration))")
        }

        // Shrink: the H.264 file to HEVC at 15 fps.
        let input = tmp.appendingPathComponent("synthetic-h264.mp4")
        let out = Shrinker.outputURL(for: input, container: .mp4)
        check(out.lastPathComponent == "synthetic-h264 (small).mp4", "shrunk file name")
        var result: Shrinker.Result?
        let sem = DispatchSemaphore(value: 0)
        Task {
            result = try? await Shrinker().shrink(input, to: out, encoding: Encoding(codec: .hevc, quality: 0.6, fps: 15, retina: false),
                                                  container: .mp4) { _ in }
            sem.signal()
        }
        sem.wait()
        check(result != nil && FileManager.default.fileExists(atPath: out.path), "Shrink a Video wrote a file")
        check(Shrinker.outputSize(source: CGSize(width: 3024, height: 1964), encoding: Settings().encoding) == (1512, 982),
              "Retina source shrinks to point size")
    }

    /// Two seconds of a moving square at 30 fps through our writer settings.
    static func writeSynthetic(_ url: URL, encoding: Encoding, fileType: AVFileType = .mp4) -> Bool {
        let w = 640, h = 360
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: fileType) else { return false }
        // Like the recorder's crash-safe file: written in pieces.
        if fileType == .mov { writer.movieFragmentInterval = CMTime(value: 1, timescale: 2) }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: VideoSettings.video(encoding, width: w, height: h))
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: w,
            kCVPixelBufferHeightKey as String: h])
        writer.add(input)
        guard writer.startWriting() else { print(writer.error ?? ""); return false }
        writer.startSession(atSourceTime: .zero)
        for i in 0..<60 {
            while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.005) }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
            guard let pb else { return false }
            CVPixelBufferLockBaseAddress(pb, [])
            let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRow(pb)
            for y in 0..<h {
                for x in 0..<w {
                    let inSquare = (x - i * 8 + 640) % 640 < 80 && y > 140 && y < 220
                    let p = base + y * stride + x * 4
                    p[0] = inSquare ? 40 : 240; p[1] = inSquare ? 90 : 240; p[2] = inSquare ? 200 : 240; p[3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(pb, [])
            adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 60, timescale: 30))
        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting { sem.signal() }
        sem.wait()
        return writer.status == .completed
    }

    /// After a recording stops: the crash-safe MOV becomes a fast-start MP4 or a GIF; files cut short are recovered.
    static func recordingChecks(_ model: AppModel, tmp: URL) {
        let folder = tmp.appendingPathComponent("recordings")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let partial = folder.appendingPathComponent(PartialRecording.partialName(for: "Recording A"))
        check(writeSynthetic(partial, encoding: Encoding(codec: .hevc, quality: 0.65, fps: 30, retina: false), fileType: .mov),
              "crash-safe MOV written")
        func run(_ body: @escaping () async throws -> Void) -> Error? {
            var err: Error?, done = false
            Task.detached { do { try await body() } catch { err = error }; done = true }
            wait(30) { done }
            return err
        }
        let mp4 = folder.appendingPathComponent("Recording A.mp4")
        let remuxErr = run { try await PostRecording.remux(partial, to: mp4) }
        check(remuxErr == nil, "MOV is rewritten as MP4 (\(String(describing: remuxErr)))")
        if let data = try? Data(contentsOf: mp4), let moov = data.range(of: Data("moov".utf8)), let mdat = data.range(of: Data("mdat".utf8)) {
            check(moov.lowerBound < mdat.lowerBound, "the MP4 starts playing at once (index before the picture data)")
        } else { check(false, "MP4 has an index and picture data") }
        var duration = 0.0, codec: FourCharCode = 0
        _ = run {
            let a = AVURLAsset(url: mp4)
            duration = try await a.load(.duration).seconds
            if let t = try await a.loadTracks(withMediaType: .video).first, let d = try await t.load(.formatDescriptions).first {
                codec = CMFormatDescriptionGetMediaSubType(d)
            }
        }
        check(abs(duration - 2) < 0.2 && codec == 0x6876_6331, "MP4 keeps the HEVC picture and length without re-encoding (\(duration) s)")
        check(Shrinker.size(mp4) > 0 && (0.5...1.05).contains(Double(Shrinker.size(mp4)) / Double(max(1, Shrinker.size(partial)))),
              "MP4 is no bigger than the recording (only the crash-safe pieces' overhead goes) (\(Shrinker.size(partial)) → \(Shrinker.size(mp4)) bytes)")

        // GIF at 10 fps, 320 px wide: 20 frames of 0.1 s, looping.
        var gifOptions = GIFOptions(); gifOptions.fps = 10; gifOptions.maxWidth = 320
        let gif = folder.appendingPathComponent("Recording A.gif")
        var lastProgress = 0.0
        let gifErr = run { try await PostRecording.gif(from: partial, to: gif, options: gifOptions) { lastProgress = $0 } }
        check(gifErr == nil, "GIF made (\(String(describing: gifErr)))")
        if let src = CGImageSourceCreateWithURL(gif as CFURL, nil) {
            let frames = CGImageSourceGetCount(src)
            let first = CGImageSourceCreateImageAtIndex(src, 0, nil)
            let props = CGImageSourceCopyPropertiesAtIndex(src, 1, nil) as? [CFString: Any]
            let delay = (props?[kCGImagePropertyGIFDictionary] as? [CFString: Any])?[kCGImagePropertyGIFDelayTime] as? Double
            let loop = ((CGImageSourceCopyProperties(src, nil) as? [CFString: Any])?[kCGImagePropertyGIFDictionary] as? [CFString: Any])?[kCGImagePropertyGIFLoopCount] as? Int
            check(frames == 20, "GIF has 20 frames for 2 s at 10 fps (\(frames))")
            check(first?.width == 320 && first?.height == 180, "GIF is 320 px wide, same shape (\(first?.width ?? 0)×\(first?.height ?? 0))")
            check(delay.map { abs($0 - 0.1) < 0.005 } == true && loop == 0, "GIF frames last 0.1 s and it loops")
            if let f0 = first, let f9 = CGImageSourceCreateImageAtIndex(src, 9, nil) {
                check(pixel(f0, 20, 90) != pixel(f9, 20, 90) || pixel(f0, 200, 90) != pixel(f9, 200, 90), "GIF frames move (the square travels)")
            }
        } else { check(false, "GIF can be read") }
        check(lastProgress == 1, "GIF progress reaches the end")

        // Recovery at launch: a hidden partial file comes back under a visible name; other files are left alone.
        let cut = folder.appendingPathComponent(PartialRecording.partialName(for: "Recording B"))
        try? FileManager.default.copyItem(at: partial, to: cut)
        let recovered = PostRecording.recoverPartials(in: folder)
        check(recovered.map(\.lastPathComponent).sorted() == ["Recording A (recovered).mov", "Recording B (recovered).mov"],
              "recordings cut short are recovered: \(recovered.map(\.lastPathComponent))")
        check(FileManager.default.fileExists(atPath: mp4.path) && FileManager.default.fileExists(atPath: gif.path), "finished files are untouched")
        check(PostRecording.recoverPartials(in: folder).isEmpty, "recovering twice finds nothing more")
        check(PostRecording.freeSpace(at: folder.appendingPathComponent("not yet made/deeper")) > 0, "free disk space is read (even for a folder not made yet)")

        // Menu and commands.
        let controller = AppController(model: model, scratchFolder: tmp.appendingPathComponent("scratch"))
        let titles = controller.buildMenu().items.map(\.title)
        for t in ["Record a GIF…", "Record Sound Only", "Convert a Video to GIF…"] { check(titles.contains(t), "menu has \(t)") }
        controller.toggleDrawing()
        check(System.recorded.contains("toast Drawing works while recording"), "drawing outside a recording explains itself")
        controller.togglePause()
        check(!controller.isRecordingPaused, "pause does nothing when not recording")
        var converted: URL?? = .none
        controller.convertToGIF(mp4) { converted = .some($0) }
        wait(30) { converted != nil }
        check((converted ?? nil)?.lastPathComponent == "Recording A 2.gif" || (converted ?? nil)?.pathExtension == "gif",
              "Convert a Video to GIF writes a GIF next to the video (\(String(describing: converted ?? nil)))")
        let overlay = RecordingOverlay(showClicks: true, highlightPointer: false, showKeys: true, drawFadeSeconds: 3)
        overlay.show(on: [])
        check(System.recorded.contains("recording overlay true false true"), "clicks and keys layer is shown (recorded)")
        overlay.click(at: CGPoint(x: 10, y: 10), right: false)
        check(overlay.ripples.count == 1, "a click makes a ripple")
        overlay.beginStroke(.zero); overlay.continueStroke(CGPoint(x: 5, y: 5)); overlay.endStroke()
        check(overlay.strokes.count == 1 && overlay.strokes[0].points.count == 2 && overlay.strokes[0].finished != nil, "drawing makes a stroke")
        overlay.clearDrawing()
        check(overlay.strokes.isEmpty, "C clears the drawing")
        var cameraOK = false
        CameraBubble().show(size: 180, circle: true, near: .zero) { cameraOK = $0 }
        check(cameraOK && System.recorded.contains("camera bubble"), "camera bubble is shown (recorded)")
    }

    /// The recording editor on a generated 2-second video (640×360, a square moving right) with clicks noted.
    static func recordingEditorChecks(_ model: AppModel, tmp: URL) {
        let folder = tmp.appendingPathComponent("editing")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let video = folder.appendingPathComponent("Take.mp4")
        check(writeSynthetic(video, encoding: Encoding(codec: .h264, quality: 0.7, fps: 30, retina: false)), "video to edit written")
        let controller = AppController(model: model, scratchFolder: tmp.appendingPathComponent("scratch"))
        var track = RecordingTrack(width: 640, height: 360)
        for i in 0...60 { track.pointer.append(.init(t: Double(i) / 30, x: 0.2, y: 0.5)) }
        track.clicks = [.init(t: 0.9, x: 0.2, y: 0.5)]
        check(controller.recordingData.save(RecordingSidecar(fileName: "Take.mp4", track: track), for: video), "clicks noted while recording are kept")
        check(controller.recordingData.folder.path.hasPrefix(tmp.path), "self-test recording data lives in the temporary folder")
        let titles = controller.buildMenu().items.map(\.title)
        check(titles.contains("Edit a Recording…"), "menu has Edit a Recording…")
        RecordingEditorWindowController.open(video, app: controller)
        check(System.recorded.contains("recording editor Take.mp4"), "the recording editor opens (recorded)")

        let m = RecordingEditorModel(url: video, store: controller.recordingData)
        var loaded = false
        Task { await m.load(); loaded = true }
        wait(30) { loaded && m.built != nil && !m.thumbnails.isEmpty }
        check(m.built != nil && m.failure == nil, "the editor reads the recording (\(m.failure ?? "ok"))")
        check(abs(m.edit.duration - 2) < 0.1 && m.thumbnails.count > 5, "length and picture strip (\(m.edit.duration) s, \(m.thumbnails.count) pictures)")
        check(m.edit.zooms.count == 1 && m.edit.zooms[0].automatic && abs(m.edit.zooms[0].span.start - 0.4) < 0.01,
              "a click makes an automatic zoom starting just before it")
        check(m.built?.renderSize == CGSize(width: 640, height: 360), "finished size is the recording's size")
        func still(_ at: Double) -> CGImage? {
            var img: CGImage?, done = false
            m.seek(at)
            Task { img = await m.still(); done = true }
            wait(15) { done }
            return img
        }
        // At 1.5 s the square is at x≈360–440 px on the centre row. Fully zoomed in (2×, on the left half) that spot
        // shows the white background from x≈200 instead; without the zoom it shows the orange square.
        let zoomed = still(1.5)
        m.change { $0.autoZoom = false; $0.makeAutomaticZooms(from: m.track) }
        wait(2) { false }
        let plain = still(1.5)
        m.undoLast()
        wait(1) { false }
        if let plain, let zoomed {
            check(plain.width == 640 && zoomed.width == 640, "frames come out at the finished size")
            let p = pixel(plain, 400, 180), z = pixel(zoomed, 400, 180)
            check(p.0 > p.2 + 60 && z.0 > 200 && z.2 > 200, "the zoom magnifies the clicked side (plain \(p), zoomed \(z))")
        } else { check(false, "still frames from the editor") }
        check(m.edit.zooms.count == 1, "undo brings the automatic zoom back")

        // Edits: cut 0.5–1.0, double speed for the last half second, a background with 40 pt padding.
        m.selection = TimeSpan(0.5, 1.0)
        m.cutSelection()
        m.selection = TimeSpan(1.5, 2.0)
        m.setSpeed(2)
        m.change { $0.backdrop.enabled = true; $0.backdrop.padding = 40; $0.backdrop.shadow = 0; $0.backdrop.ratio = .auto }
        wait(2) { m.built?.renderSize == CGSize(width: 720, height: 440) }
        check(abs(m.edit.outputDuration - 1.25) < 0.001, "cut and speed give 1.25 s (\(m.edit.outputDuration))")
        check(m.built?.renderSize == CGSize(width: 720, height: 440), "background adds the padding (\(String(describing: m.built?.renderSize)))")
        if let framed = still(0.2) {
            let corner = pixel(framed, 4, 4), inside = pixel(framed, 360, 60)
            check(corner != inside && corner.0 < 200, "the background shows around the video (corner \(corner), video \(inside))")
        } else { check(false, "still frame with a background") }
        m.undoLast()
        check(!m.edit.backdrop.enabled && m.edit.speeds.count == 1, "undo takes back the last change only")
        m.redoLast()

        // Export: MP4 with our small-file settings, then GIF.
        var exported: URL?, exportError: Error?, done = false
        Task {
            do { exported = try await m.export(encoding: Encoding(codec: .hevc, quality: 0.6, fps: 30, retina: false), gif: GIFOptions()) }
            catch { exportError = error }
            done = true
        }
        wait(60) { done }
        check(exported?.lastPathComponent == "Take (edited).mp4", "export writes a new file next to the recording (\(String(describing: exportError)))")
        if let exported {
            var duration = 0.0, size = CGSize.zero, codec: FourCharCode = 0, fin = false
            Task {
                let a = AVURLAsset(url: exported)
                duration = (try? await a.load(.duration).seconds) ?? 0
                if let t = try? await a.loadTracks(withMediaType: .video).first {
                    size = (try? await t.load(.naturalSize)) ?? .zero
                    if let d = try? await t.load(.formatDescriptions).first { codec = CMFormatDescriptionGetMediaSubType(d) }
                }
                fin = true
            }
            wait(10) { fin }
            check(abs(duration - 1.25) < 0.12, "exported length follows the cut and the speed (\(duration) s)")
            check(size == CGSize(width: 720, height: 440) && codec == 0x6876_6331, "exported at the finished size in HEVC (\(size))")
        }
        check(FileManager.default.fileExists(atPath: video.path) && Shrinker.size(video) > 0, "the recording itself is untouched")
        m.format = .gif
        var gif: URL?; done = false
        Task { gif = try? await m.export(encoding: Encoding(codec: .hevc, quality: 0.6, fps: 30, retina: false), gif: GIFOptions()); done = true }
        wait(60) { done }
        let gifFrames = gif.flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }.map { CGImageSourceGetCount($0) } ?? 0
        check(gif?.pathExtension == "gif" && gifFrames >= 14, "export as GIF (\(gifFrames) frames)")

        // The edits are kept: opening the recording again finds them.
        let again = RecordingEditorModel(url: video, store: controller.recordingData)
        check(again.edit.cuts == [TimeSpan(0.5, 1.0)] && again.edit.backdrop.enabled && again.track?.clicks.count == 1,
              "edits and clicks are there when the recording is opened again")
        check(!RecordingEditorWindowController.canEdit(folder.appendingPathComponent("a.gif")), "GIFs and sound recordings aren't offered for editing")
    }

    /// Grab Text extras (layouts, JSON, templates, links, files) and commands from other apps.
    static func textExtrasChecks(_ model: AppModel, pb: NSPasteboard, tmp: URL) {
        let saved = model.settings
        defer { model.settings = saved }
        let grab = TextGrab(model: model)
        let twoLines = testImage(width: 700, height: 160, text: "Grabwell reads this line\nand this second one")
        func read(_ img: CGImage) -> String? {
            var copied: String?? = .none
            grab.handle(img) { copied = .some($0) }
            wait(20) { copied != nil }
            return copied ?? nil
        }
        model.settings.textOneLine = true
        let one = read(twoLines) ?? ""
        check(one.contains("this line and this second") && !one.contains("\n"), "All on one line: \(one.debugDescription)")
        model.settings.textOneLine = false
        model.settings.textTemplate = "> {text}"
        let quoted = read(twoLines) ?? ""
        check(quoted.hasPrefix("> Grabwell reads") && pb.string(forType: .string) == quoted, "template wraps the copied text")
        model.settings.textTemplate = ""
        model.settings.textCopyFormat = .json
        let json = read(twoLines) ?? ""
        let parsed = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
        let firstLine = (parsed?["lines"] as? [[String: Any]])?.first
        check((firstLine?["text"] as? String)?.contains("Grabwell") == true && (firstLine?["width"] as? Int ?? 0) > 100,
              "JSON with positions copied")
        model.settings.textCopyFormat = .plain

        // A link in the text gets an Open Link button; the chosen web page gets its button; a QR link can open at once.
        let r = TextRecognizer.Result(lines: [RecognizedLine(text: "see https://grabwell.app/help", x: 0, y: 0, width: 10, height: 10),
                                              RecognizedLine(text: "and more", x: 0, y: 12, width: 10, height: 10)], codes: [])
        let titles = TextGrab.actions(read: "see https://grabwell.app/help\nand more", result: r, settings: model.settings, openedLink: false).map(\.0)
        check(titles == ["Join Lines", "Open Link", "Translate"], "notice buttons: \(titles)")
        System.resetRecorded()
        model.settings.textOpenCodeLinks = true
        _ = read(qrImage("https://example.org/from-a-code"))
        check(System.recorded.contains("open https://example.org/from-a-code"), "a QR code's link opens at once when chosen")
        model.settings.textOpenCodeLinks = false

        // From a picture file.
        let file = tmp.appendingPathComponent("words.png")
        try? ImageFile.encode(twoLines, format: .png, quality: 1, scale: 1)?.write(to: file)
        var fromFile: String?? = .none
        grab.handle(file: file) { fromFile = .some($0) }
        wait(20) { fromFile != nil }
        check(((fromFile ?? nil) ?? "").contains("second one"), "Grab Text from a picture file")

        // Commands from other apps.
        let controller = AppController(model: model, scratchFolder: tmp.appendingPathComponent("scratch"))
        let menu = controller.buildMenu().items.map(\.title)
        check(menu.contains("Grab Text from a Picture File…") && menu.contains("Grab Text from the Clipboard's Picture"), "menu has the new Grab Text items")
        check(controller.afterCapture.onCopyText != nil, "screenshot notices offer Copy Text")
        System.resetRecorded()
        check(controller.handleURL(URL(string: "grabwell-capture://history")!), "grabwell-capture://history is understood")
        wait(1) { System.recorded.contains("history window") }
        check(System.recorded.contains("history window"), "…and opens the history")
        check(controller.handleURL(URL(string: "grabwell-capture://edit?file=" + file.path)!), "edit?file= is understood")
        check(System.recorded.contains { $0.hasPrefix("editor window") }, "…and opens the picture in the editor")
        check(!controller.handleURL(URL(string: "grabwell-capture://erase-everything")!) && System.recorded.contains("toast Unknown command"),
              "an unknown command is refused and said so")
        check(!controller.handleURL(URL(string: "grabwell-capture://edit?file=/nonexistent/x.png")!) || System.recorded.contains("toast File not found"),
              "a missing file is said so")
        model.settings.allowURLCommands = false
        check(!controller.handleURL(URL(string: "grabwell-capture://history")!), "commands can be switched off")
        model.settings.allowURLCommands = true

        // Open With after each saved screenshot.
        model.settings.afterCaptureOpenWith = "/System/Applications/Preview.app"
        System.resetRecorded()
        var outcome: AfterCapture.Outcome?
        controller.afterCapture.handle(testImage(), scale: 2, appName: nil) { outcome = $0 }
        wait(10) { outcome != nil }
        check(System.recorded.contains { $0.hasPrefix("open Screenshot") && $0.hasSuffix("with Preview.app") }, "a saved screenshot also opens in the chosen app")
    }

    /// Uploads against a small web server on this Mac's loopback address (nothing leaves the Mac).
    static func uploadChecks(_ model: AppModel, pb: NSPasteboard, tmp: URL) {
        let saved = model.settings
        defer { model.settings = saved }
        let server = TestServer()
        guard let port = server.start() else { return check(false, "test web server starts") }
        defer { server.stop() }
        let base = "http://127.0.0.1:\(port)"
        let controller = AppController(model: model, scratchFolder: tmp.appendingPathComponent("scratch"))
        check(!controller.uploads.canUpload && !controller.buildMenu().items.map(\.title).contains("Upload"), "uploads are off until a destination is chosen")

        // A shared uploader file, double-clicked.
        let sxcu = tmp.appendingPathComponent("Example host.sxcu")
        try? Data("""
        {"Version":"14.1.0","Name":"Example host","DestinationType":"ImageUploader, FileUploader","RequestMethod":"POST",
         "RequestURL":"\(base)/upload","Headers":{"Authorization":"Bearer t0ken"},"Body":"MultipartFormData",
         "FileFormName":"image","URL":"{json:data.link}","DeletionURL":"https://i.example.com/delete/{json:data.deletehash}"}
        """.utf8).write(to: sxcu)
        controller.installUploader(sxcu)
        check(model.settings.uploadImages == .custom("Example host") && controller.uploads.canUpload, "an .sxcu file is added and used for pictures")
        check(controller.buildMenu().items.map(\.title).contains("Upload"), "the menu gets Upload")
        let stored = controller.uploads.folder.appendingPathComponent("Example host.sxcu")
        let perms = (try? FileManager.default.attributesOfItem(atPath: stored.path)[.posixPermissions] as? NSNumber)?.intValue
        check(perms == 0o600, "uploader files (which may hold a token) are readable by this user only")

        // Screenshot → uploaded → link on the clipboard and in the history.
        model.settings.uploadAfterScreenshot = true
        model.settings.copyLinkAfterUpload = true
        controller.afterCapture.handle(testImage(width: 300, height: 120), scale: 2, appName: "Tester")
        wait(15) { pb.string(forType: .string) == "https://i.example.com/abc.png" }
        check(pb.string(forType: .string) == "https://i.example.com/abc.png", "after a screenshot the upload's link is copied")
        let req = server.requests.first { $0.path == "/upload" }
        check(req?.method == "POST" && req?.headers["authorization"] == "Bearer t0ken", "the uploader's request and header are sent")
        check(req.map { $0.body.range(of: Data([0x89, 0x50, 0x4E, 0x47])) != nil && String(decoding: $0.body, as: UTF8.self).contains("name=\"image\"; filename=\"Screenshot ") } == true,
              "the picture is sent as a PNG in the form field")
        wait(2) { controller.history.store.items.first?.link != nil }
        check(controller.history.store.items.first?.link == "https://i.example.com/abc.png"
              && controller.history.store.items.first?.deletionLink == "https://i.example.com/delete/del1", "the history keeps the link and the deletion link")
        check(controller.afterCapture.uploadAvailable(), "screenshot notices offer Upload")

        // Captures started by a grabwell-capture:// address aren't uploaded automatically.
        let before = server.requests.count
        controller.handleURL(URL(string: "grabwell-capture://history")!)
        var done = false
        controller.afterCapture.handle(testImage(width: 200, height: 100), scale: 2, appName: nil) { _ in done = true }
        wait(5) { done }
        wait(1) { false }
        check(server.requests.count == before, "no automatic upload after a command from another app")

        // A refusal is explained in plain words.
        var u = CustomUploader(name: "Refuses", requestURL: base + "/fail")
        u.url = "{json:url}"
        _ = try? controller.uploads.add(u)
        var failure: Error?
        done = false
        Task { do { _ = try await controller.uploads.upload(data: Data([1]), fileName: "a.png", kind: .image, to: .custom("Refuses")) } catch { failure = error }; done = true }
        wait(10) { done }
        check(failure.map { UploadManager.explain($0).contains("refused") } == true, "a 403 is explained (\(failure.map(UploadManager.explain) ?? "no error"))")

        // S3-compatible storage: a signed PUT, then a plain or an expiring link.
        model.settings.s3.endpoint = base
        model.settings.s3.bucket = "shots"
        model.settings.s3.accessKeyID = "AKTEST"
        model.settings.s3.folder = "pics"
        Secrets.set("s3cret", for: "s3:AKTEST")
        var result: UploadResult?
        done = false
        let payload = Data("picture bytes".utf8)
        Task { result = try? await controller.uploads.upload(data: payload, fileName: "My shot.png", kind: .image, to: .s3); done = true }
        wait(10) { done }
        let put = server.requests.first { $0.method == "PUT" }
        check(put?.path == "/shots/pics/My%20shot.png" && put?.body == payload, "S3: the file is PUT into the bucket's folder (\(put?.path ?? "nothing"))")
        check(put?.headers["authorization"]?.hasPrefix("AWS4-HMAC-SHA256 Credential=AKTEST/") == true
              && put?.headers["x-amz-content-sha256"] == S3Signer.sha256(payload), "S3: the request is signed")
        check(result?.link == base + "/shots/pics/My%20shot.png", "S3: the plain link (\(result?.link ?? "none"))")
        model.settings.s3.expiresHours = 24
        done = false
        Task { result = try? await controller.uploads.upload(data: payload, fileName: "b.png", kind: .image, to: .s3); done = true }
        wait(10) { done }
        check(result?.link?.contains("X-Amz-Expires=86400") == true && result?.link?.contains("X-Amz-Signature=") == true, "S3: an expiring link")

        // A link shortener (the whole answer is the link).
        var short = CustomUploader(name: "Shortener", requestURL: base + "/short")
        short.destinationType = "URLShortener"
        short.requestMethod = "GET"
        short.body = .none
        short.parameters = ["url": "{input}"]
        _ = try? controller.uploads.add(short)
        model.settings.shortener = .custom("Shortener")
        model.settings.shortenLinks = true
        done = false
        Task { result = try? await controller.uploads.upload(data: Data([1]), fileName: "c.png", kind: .image, to: .custom("Example host")); done = true }
        wait(10) { done }
        check(result?.link == "https://sho.rt/x", "links are shortened when chosen (\(result?.link ?? "none"))")
        check(server.requests.contains { $0.path.hasPrefix("/short?url=https://i.example.com/abc.png") || $0.path.hasPrefix("/short?url=https%3A") },
              "the shortener gets the long link")
        controller.uploads.remove("Shortener")
        check(model.settings.shortener == .none, "removing an uploader stops it being used")
    }

    static func controllerChecks(_ model: AppModel, tmp: URL) {
        let controller = AppController(model: model, scratchFolder: tmp.appendingPathComponent("scratch"))
        let titles = controller.buildMenu().items.map(\.title)
        check(titles.contains("Capture Area or Window") && titles.contains("Grab Text") && titles.contains("Start Recording…")
              && titles.contains("Shrink a Video…"), "menu has the main commands")
        if let screen = NSScreen.screens.first {
            let img = testImage(width: Int(screen.frame.width * 2), height: Int(screen.frame.height * 2))
            let frozen = FrozenScreen(screen: screen, displayID: screen.displayID ?? 0, image: img)
            let sel = Selection(frozen: frozen, rect: CGRect(x: 10, y: 20, width: 100, height: 50), wholeScreen: false, window: nil)
            check(sel.image?.width == 200 && sel.image?.height == 100, "selection crops full Retina pixels")
            check(abs(sel.globalTopLeft[2] - 100) < 0.01, "last area is remembered in points")
        }
    }
}

extension SelfTest {
    /// M2: history hooks, pins, All-in-One actions, delayed capture, macOS screenshots, web pages.
    static func captureExtrasChecks(_ model: AppModel, pb: NSPasteboard, tmp: URL) {
        System.resetRecorded()
        model.settings.saveScreenshot = true
        model.settings.copyScreenshot = true
        model.settings.clipboardContent = .image
        model.settings.historyIndexText = false
        let controller = AppController(model: model, scratchFolder: tmp.appendingPathComponent("scratch2"))
        let history = controller.history
        check(history.folder.path.hasPrefix(tmp.path), "self-test history lives in the temporary folder")
        let titles = controller.buildMenu().items.map(\.title)
        for t in ["All-in-One Capture", "Capture Window", "Scrolling Capture", "Capture Web Page…", "Capture History…",
                  "Grab Text from the Last Area Again", "Recent Captures"] {
            check(titles.contains(t), "menu has \(t)")
        }
        guard let screen = NSScreen.screens.first else { return }
        let frozen = FrozenScreen(screen: screen, displayID: screen.displayID ?? 0,
                                  image: testImage(width: Int(screen.frame.width * 2), height: Int(screen.frame.height * 2)))
        let sel = Selection(frozen: frozen, rect: CGRect(x: 10, y: 20, width: 100, height: 50), wholeScreen: false, window: nil)

        // A screenshot lands in the history, pointing at the saved file.
        controller.deliver(sel, purpose: .screenshot, app: "Tester")
        wait { history.store.items.count == 1 }
        let first = history.store.items.first
        check(first?.kind == .screenshot && first?.app == "Tester", "screenshot is added to the history")
        check(first?.fileURL.map { FileManager.default.fileExists(atPath: $0.path) } == true && first?.ownsFile == false,
              "history points at the saved file (not a copy)")
        check(first?.thumbnail.map { FileManager.default.fileExists(atPath: $0) } == true, "history has a thumbnail")
        let menuAfter = controller.buildMenu().items.first { $0.title == "Recent Captures" }?.submenu?.items.count
        check(menuAfter == 1, "recent captures submenu lists it")

        // All-in-One: no action does nothing; Pin pins and keeps it in the history.
        controller.deliver(sel, purpose: .allInOne, app: nil)
        check(history.store.items.count == 1, "All-in-One with no action chosen does nothing")
        var pinSel = sel
        pinSel.action = .pin
        controller.deliver(pinSel, purpose: .allInOne, app: nil)
        check(System.recorded.contains("pin 200x100"), "All-in-One › Pin pins the area at full pixels")
        check(history.store.items.count == 2 && history.store.items[0].ownsFile, "a pinned area is kept in the history (own copy)")

        // Capture After a Delay (no countdown in the self-test) goes through the usual steps.
        controller.deliver(sel, purpose: .delayed, app: nil)
        wait { history.store.items.count == 3 }
        check(history.store.items.count == 3, "delayed capture is saved and added to the history")

        // Pin the last screenshot.
        System.resetRecorded()
        controller.pinLast()
        check(System.recorded.contains { $0.hasPrefix("pin ") }, "Pin the Last Screenshot pins it")
        controller.showHistory()
        check(System.recorded.contains("history window"), "Show History opens the history window")

        // Text grabs are kept too, and remember their own last area.
        controller.textGrab.handle(testImage(width: 700, height: 120, text: "Grabwell history check"))
        wait(30) { history.store.items.first?.kind == .text }
        check(history.store.items.first?.kind == .text && history.store.items.first?.text.contains("history") == true,
              "text grab is added to the history with its text")
        controller.deliver(sel, purpose: .text, app: nil)
        check(model.settings.lastTextArea != nil && model.settings.lastTextArea?[2] == 100, "Grab Text remembers its own last area")
        wait(30) { Toast.lastShown?.title == "No text found" }  // a blank area: let that read finish before going on
        check(history.store.search("history check", filter: .all).count >= 1, "history search finds text grabs")

        // macOS screenshots: copied at once; our own files are not copied a second time.
        let macFolder = tmp.appendingPathComponent("macshots")
        try? FileManager.default.createDirectory(at: macFolder, withIntermediateDirectories: true)
        let macShot = macFolder.appendingPathComponent("Screenshot 2026-12-20 at 10.00.00.png")
        try? ImageFile.encode(testImage(width: 321, height: 123), format: .png, quality: 1, scale: 1)?.write(to: macShot)
        let before = history.store.items.count
        controller.systemScreenshotArrived(macShot)
        check(pb.data(forType: .png).flatMap { NSBitmapImageRep(data: $0) }?.pixelsWide == 321, "a macOS screenshot is copied to the clipboard")
        check(history.store.items.count == before + 1, "a macOS screenshot is added to the history")
        Clipboard.copyText("unchanged")
        if let own = history.store.items.first(where: { $0.kind == .screenshot && !$0.ownsFile && $0.app == "Tester" })?.fileURL {
            controller.systemScreenshotArrived(own)
            check(pb.string(forType: .string) == "unchanged", "our own saved screenshots aren't copied again by the watcher")
        }

        // The folder watcher sees a new file and hands it over once complete.
        var handed: URL?
        let watcher = SystemScreenshotWatcher { handed = $0 }
        watcher.start(folder: macFolder)
        let newShot = macFolder.appendingPathComponent("Screenshot 2026-12-20 at 10.00.01.png")
        try? ImageFile.encode(testImage(width: 50, height: 50), format: .png, quality: 1, scale: 1)?.write(to: newShot)
        wait(5) { handed != nil }
        watcher.stop()
        check(handed?.lastPathComponent == newShot.lastPathComponent, "the screenshot-folder watcher reports a new screenshot")

        // Web page: a local page 3000 points tall is captured whole.
        let page = tmp.appendingPathComponent("page.html")
        try? "<html><body style='margin:0'><div style='height:3000px;background:linear-gradient(#f00,#00f)'>Top</div></body></html>"
            .write(to: page, atomically: true, encoding: .utf8)
        var web: Result<CGImage, Error>?
        let capturer = WebCapture()
        capturer.capture(page, width: 800) { web = $0 }
        wait(30) { web != nil }
        if case .success(let img) = web {
            let scale = CGFloat(img.width) / 800
            check(abs(CGFloat(img.height) / scale - 3000) < 40, "web page is captured top to bottom (\(img.width)×\(img.height))")
        } else {
            check(false, "web page capture: \(String(describing: web))")
        }

        // Stitched pictures of all screens: one screen gives the screen itself.
        check(ScreenGrab.joined([frozen])?.0.width == frozen.image.width, "all screens with one screen is that screen")
    }
}

extension SelfTest {
    /// One pixel's colour (0–255), top-left origin.
    static func pixel(_ img: CGImage, _ x: Int, _ y: Int) -> (Int, Int, Int) {
        var buf = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &buf, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: -x, y: -(img.height - 1 - y), width: img.width, height: img.height))
        return (Int(buf[0]), Int(buf[1]), Int(buf[2]))
    }

    /// Left half black, right half white.
    static func splitImage(width: Int, height: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(.white); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(.black); ctx.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        return ctx.makeImage()!
    }

    /// M3: the annotation editor, driven without showing it.
    static func editorChecks(_ model: AppModel, pb: NSPasteboard, tmp: URL) {
        System.resetRecorded()
        let app = AppController(model: model, scratchFolder: tmp.appendingPathComponent("scratch3"))
        let em = EditorModel(image: testImage(width: 400, height: 200), scale: 2)
        let canvas = EditorCanvas(model: em)
        check(em.doc.size == CGSize(width: 200, height: 100), "editor works in points (Retina picture at half size)")

        // Drawing a rectangle with the pointer.
        em.tool = .rectangle
        canvas.pointerDown(CGPoint(x: 20, y: 20)); canvas.pointerDragged(CGPoint(x: 80, y: 60)); canvas.pointerUp()
        check(em.doc.annotations.count == 1 && em.selected == em.doc.annotations.first?.id, "drawing a rectangle adds it and selects it")
        check(em.stack.canUndo && em.dirty, "drawing is one undoable step")
        guard let flat = em.flattened else { return check(false, "editor draws the finished picture") }
        check(flat.width == 400 && flat.height == 200, "finished picture keeps full pixels")
        let edge = pixel(flat, 42, 80), inside = pixel(flat, 100, 80)
        check(edge.0 > 180 && edge.1 < 100, "rectangle outline is drawn in red (\(edge))")
        check(inside == (255, 255, 255), "rectangle inside is left clear")

        // A click with a drawing tool on a mark selects it; a slip is not kept.
        em.selected = nil
        em.tool = .arrow
        canvas.pointerDown(CGPoint(x: 20, y: 40)); canvas.pointerUp()
        check(em.doc.annotations.count == 1 && em.selected != nil, "a click on a mark selects it instead of adding a dot")

        // Style changes go to the selected mark, as one step.
        var st = em.style; st.color = .blue; em.style = st
        check(em.doc.annotations.first?.color == .blue, "changing the colour changes the selected mark")
        em.undo()
        check(em.doc.annotations.first?.color == .red, "undo puts the colour back")
        em.undo()
        check(em.doc.annotations.isEmpty, "undo removes the rectangle")
        em.redo()
        check(em.doc.annotations.count == 1, "redo brings it back")

        // Arrow with Shift snaps to 45°.
        em.tool = .arrow
        canvas.pointerDown(CGPoint(x: 100, y: 50)); canvas.pointerDragged(CGPoint(x: 150, y: 53), shift: true); canvas.pointerUp()
        check(em.doc.annotations.last?.kind == .arrow && em.doc.annotations.last?.points[1].y == 50, "Shift keeps an arrow straight")

        // Text: click, type, finish.
        em.tool = .text
        canvas.pointerDown(CGPoint(x: 120, y: 10))
        check(canvas.isEditingText, "the text tool starts typing where clicked")
        canvas.typeText("Hello")
        canvas.endTextEditing()
        let text = em.doc.annotations.last
        check(text?.kind == .text && text?.text == "Hello" && (text?.box.width ?? 0) > 20, "typed text becomes a mark sized to its words")
        em.tool = .text
        canvas.pointerDown(CGPoint(x: 10, y: 80)); canvas.endTextEditing()
        check(em.doc.annotations.last?.kind != .text || em.doc.annotations.last?.text == "Hello", "empty text is not kept")

        // Step numbers count up.
        em.tool = .counter
        canvas.pointerDown(CGPoint(x: 30, y: 85)); canvas.pointerUp()
        canvas.pointerDown(CGPoint(x: 60, y: 85)); canvas.pointerUp()
        let numbers = em.doc.annotations.filter { $0.kind == .counter }.map(\.number)
        check(numbers == [1, 2], "step numbers count 1, 2 (\(numbers))")
        em.duplicateSelected()
        check(em.doc.annotations.last?.number == 3, "a duplicated step number takes the next number")
        em.deleteSelected()
        check(em.doc.annotations.filter { $0.kind == .counter }.count == 2, "delete removes the selected mark")

        // Blur, pixelate and spotlight change the picture underneath.
        let split = EditorModel(image: splitImage(width: 400, height: 200), scale: 2)
        let sc = EditorCanvas(model: split)
        split.tool = .blur
        sc.pointerDown(CGPoint(x: 80, y: 10)); sc.pointerDragged(CGPoint(x: 120, y: 50)); sc.pointerUp()
        split.tool = .pixelate
        sc.pointerDown(CGPoint(x: 80, y: 60)); sc.pointerDragged(CGPoint(x: 120, y: 95)); sc.pointerUp()
        if let f = split.flattened {
            let blurred = pixel(f, 198, 60)
            check(blurred.0 > 30 && blurred.0 < 225, "blur mixes the edge (\(blurred))")
            let block = (0..<10).map { pixel(f, 180 + $0, 150).0 }
            check(Set(block).count <= 3, "pixelate makes flat blocks (\(block))")
            check(pixel(f, 300, 20) == (255, 255, 255), "the rest of the picture is untouched")
        }
        split.tool = .spotlight
        sc.pointerDown(CGPoint(x: 140, y: 10)); sc.pointerDragged(CGPoint(x: 190, y: 50)); sc.pointerUp()
        if let f = split.flattened {
            check(pixel(f, 330, 60).0 > 240 && pixel(f, 330, 180).0 < 160, "spotlight darkens only outside its box")
        }

        // Crop.
        em.tool = .crop
        canvas.pointerDown(CGPoint(x: 10, y: 10)); canvas.pointerDragged(CGPoint(x: 110, y: 60)); canvas.pointerUp()
        em.applyCrop()
        check(em.flattened?.width == 200 && em.flattened?.height == 100, "crop keeps the chosen area at full pixels")
        em.resetCrop()
        check(em.flattened?.width == 400, "the crop can be undone")

        // Editable copy: save and open again, marks intact.
        let projectURL = tmp.appendingPathComponent("test.gwcapture")
        try? em.projectData().write(to: projectURL)
        let reopened = EditorWindowController.open(file: projectURL, app: app)
        check(reopened?.model.doc == em.doc, "an editable copy opens with every mark changeable")
        check(System.recorded.contains("editor window 400x200"), "opening shows the editor (recorded)")

        // Done without a waiting capture: copies and saves a new file (and adds it to the history).
        let c = EditorWindowController.open(image: testImage(width: 300, height: 150), scale: 1, source: nil, app: app)
        c.model.tool = .rectangle
        c.canvas.pointerDown(CGPoint(x: 10, y: 10)); c.canvas.pointerDragged(CGPoint(x: 60, y: 60)); c.canvas.pointerUp()
        let historyBefore = app.history.store.items.count
        c.done()
        check(pb.data(forType: .png).flatMap { NSBitmapImageRep(data: $0) }?.pixelsWide == 300, "Done copies the edited picture")
        check(c.model.source.map { FileManager.default.fileExists(atPath: $0.path) } == true, "Done saves a new file when there was none")
        check(app.history.store.items.count == historyBefore + 1, "the saved edit is added to the history")
        // Saving over a file refreshes its history entry instead of adding one.
        if let src = c.model.source, let img = c.model.flattened {
            let n = app.history.store.items.count
            c.save(img, to: src)
            check(app.history.store.items.count == n, "saving over a file doesn't add a second history entry")
        }

        // Done with a waiting capture hands the picture on.
        var handed: CGImage?
        let h = EditorWindowController.open(image: testImage(width: 120, height: 60), scale: 2, source: nil, app: app) { img, _ in handed = img }
        h.done()
        check(handed?.width == 120, "Done hands the edited capture on to the usual steps")

        // Entry points.
        if let screen = NSScreen.screens.first {
            let frozen = FrozenScreen(screen: screen, displayID: screen.displayID ?? 0,
                                      image: testImage(width: Int(screen.frame.width * 2), height: Int(screen.frame.height * 2)))
            var sel = Selection(frozen: frozen, rect: CGRect(x: 10, y: 20, width: 100, height: 50), wholeScreen: false, window: nil)
            sel.action = .edit
            System.resetRecorded()
            app.deliver(sel, purpose: .allInOne, app: nil)
            check(System.recorded.contains("editor window 200x100"), "All-in-One › Edit opens the area in the editor")
            model.settings.openEditorAfterCapture = true
            System.resetRecorded()
            app.deliver(sel, purpose: .screenshot, app: nil)
            check(System.recorded.contains("editor window 200x100") && !System.recorded.contains { $0.hasPrefix("toast") },
                  "with 'open in the editor first', a screenshot waits in the editor")
            model.settings.openEditorAfterCapture = false
            app.deliver(Selection(frozen: frozen, rect: sel.rect, wholeScreen: false, window: nil), purpose: .screenshot, app: nil)
            wait { Toast.lastShown?.actions.contains { $0.0 == "Edit" } == true }
            check(Toast.lastShown?.actions.contains { $0.0 == "Edit" } == true, "the preview has an Edit button")
        }
        let titles = app.buildMenu().items.map(\.title)
        check(titles.contains("Open in Editor…") && titles.contains("Edit the Last Screenshot"), "menu has the editor commands")
    }
}

extension SelfTest {
    static func readText(_ img: CGImage) -> String {
        guard let r = try? TextRecognizer.recognize(img, languages: [], readCodes: false) else { return "" }
        return TextRecognizer.text(r, keepLineBreaks: false)
    }

    /// M4: backgrounds and hiding things.
    static func beautifyRedactChecks(_ model: AppModel, pb: NSPasteboard, tmp: URL) {
        // Finding sensitive text, with boxes on the words.
        let mail = testImage(width: 900, height: 120, text: "Contact jane.doe@example.com today")
        let found = (try? Redaction.find(in: mail, scale: 1, kinds: Set(SensitiveText.Kind.allCases))) ?? []
        check(found.count == 1 && found.first?.kind == .email, "finds the e-mail address in a picture (\(found.map(\.text)))")
        if let box = found.first?.box { check(box.minX > 60 && box.maxX < 700, "the box covers the address, not the whole line (\(box))") }

        let em = EditorModel(image: mail, scale: 1)
        var result: [Redaction.Found]?
        em.hideSensitive(kinds: Set(SensitiveText.Kind.allCases), words: ["today"], style: .pixelate, wait: true) { result = $0 }
        check(result?.count == 2 && em.doc.annotations.count == 2, "Hide Sensitive Info covers the address and a listed word in one step")
        check(em.doc.hasRedactions, "the document knows it holds hidden parts (for the editable-copy warning)")
        if let f = em.flattened {
            let t = readText(f)
            check(!t.contains("example") && !t.lowercased().contains("today") && t.contains("Contact"), "covered text can't be read back, the rest can (\(t))")
        }
        em.undo()
        check(em.doc.annotations.isEmpty, "Hide Sensitive Info is one undo step")

        // Strength floor: a light pixelate still hides the text.
        let secret = testImage(width: 700, height: 120, text: "SECRET CODE 48213")
        let fm = EditorModel(image: secret, scale: 1)
        let fc = EditorCanvas(model: fm)
        fm.tool = .pixelate
        var st = fm.style; st.strength = 2; fm.style = st
        fc.pointerDown(CGPoint(x: 10, y: 10)); fc.pointerDragged(CGPoint(x: 600, y: 80)); fc.pointerUp()
        let floor = fm.doc.annotations.first?.floor ?? 0
        check(floor > 2, "a light pixelate over text gets a stronger floor (\(floor))")
        if let f = fm.flattened {
            let t = readText(f)
            check(!t.contains("SECRET") && !t.contains("48213"), "text under a light pixelate stays unreadable (\(t))")
        }

        // Solid redact.
        let rm = EditorModel(image: testImage(width: 200, height: 100), scale: 1)
        rm.doc.annotations = [Annotation(kind: .redact, points: [CGPoint(x: 10, y: 10), CGPoint(x: 60, y: 50)])]
        if let f = rm.flattened { check(pixel(f, 30, 30) == (0, 0, 0), "Redact draws a solid black bar") }

        // Backgrounds.
        let bm = EditorModel(image: testImage(width: 400, height: 200), scale: 2)
        var b = Backdrop(); b.enabled = true; b.padding = 48; b.watermark = "grabwell.app"
        bm.setBackdrop(b)
        if let f = bm.flattened {
            check(f.width == 592 && f.height == 392, "background adds the padding at full pixels (\(f.width)×\(f.height))")
            let corner = pixel(f, 4, 4)
            check(corner != (255, 255, 255) && corner.0 > 60, "the corner shows the gradient (\(corner))")
            check(pixel(f, 296, 196) == (255, 255, 255), "the picture sits in the middle")
        }
        let canvas = EditorCanvas(model: bm)
        check(canvas.frame.size == CGSize(width: 296, height: 196), "the editor shows the background around the picture")
        b.ratio = .twitter
        bm.setBackdrop(b)
        check(bm.flattened.map { ($0.width, $0.height) }.map { $0 == (1200, 675) } == true, "X / Twitter size comes out at exactly 1200 × 675")
        b.ratio = .auto; b.fill = .matched
        bm.setBackdrop(b)
        if let f = bm.flattened { check(pixel(f, 4, 4).0 < 250, "a white picture gets a matched, darker background") }
        bm.tool = .crop
        check(EditorCanvas(model: bm).frame.size == CGSize(width: 200, height: 100), "cropping shows the whole picture without the background")

        // Every capture: hide sensitive information first, then copy.
        let after = AfterCapture(model: model, scratchFolder: tmp.appendingPathComponent("scratch4"))
        model.settings.autoRedact = true
        model.settings.redactStyle = .redact
        var outcome: AfterCapture.Outcome?
        after.handle(mail, scale: 1, appName: nil) { outcome = $0 }
        wait(30) { outcome != nil }
        let copied = pb.data(forType: .png).flatMap { NSBitmapImageRep(data: $0)?.cgImage }
        check(outcome?.copied == true && copied.map { !readText($0).contains("example") } == true, "auto-hide covers the address before it's copied")
        check(Toast.lastShown?.detail.hasPrefix("Hidden: 1 e-mail address") == true, "the preview says what was hidden (\(Toast.lastShown?.detail ?? ""))")
        model.settings.autoRedact = false

        // Every capture: on the background.
        model.settings.beautifyEveryCapture = true
        model.settings.backdrop = Backdrop()
        outcome = nil
        after.handle(testImage(width: 300, height: 150), scale: 1, appName: nil) { outcome = $0 }
        wait { outcome != nil }
        let saved = outcome?.file.flatMap { NSImage(contentsOf: $0) }?.representations.first?.pixelsWide
        check(saved == 396, "with 'every screenshot on a background', the saved file has it (\(saved ?? 0) px wide)")
        model.settings.beautifyEveryCapture = false

        // The editor remembers the last background for the next picture.
        let app = AppController(model: model, scratchFolder: tmp.appendingPathComponent("scratch5"))
        var last = Backdrop(); last.enabled = true; last.padding = 20
        model.settings.backdrop = last
        let ed = EditorWindowController.open(image: testImage(width: 100, height: 50), scale: 1, source: nil, app: app)
        check(ed.model.doc.backdrop?.padding == 20 && !ed.model.dirty, "a new picture starts with the last background used")
        model.settings.backdrop = Backdrop()
    }
}

extension SelfTest {
    /// White, with a black 50×50 square in the top-left corner.
    static func squareImage() -> CGImage {
        let ctx = ImageTools.context(400, 200)!
        ctx.setFillColor(.white); ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
        ctx.setFillColor(.black); ctx.fill(CGRect(x: 0, y: 150, width: 50, height: 50))
        return ctx.makeImage()!
    }

    /// M5: rotate and flip, colours, QR codes, image tools.
    static func toolsChecks(_ model: AppModel, pb: NSPasteboard, tmp: URL) {
        // Rotate and flip: the picture and its marks turn together.
        let em = EditorModel(image: squareImage(), scale: 1)
        em.doc.annotations = [Annotation(kind: .rectangle, points: [CGPoint(x: 0, y: 0), CGPoint(x: 50, y: 50)])]
        em.rotate(clockwise: true)
        if let f = em.flattened {
            check(f.width == 200 && f.height == 400, "rotating turns the picture (\(f.width)×\(f.height))")
            check(pixel(f, 175, 25) == (0, 0, 0), "the square is now top right")
            check(pixel(f, 175, 2).0 > 180 && pixel(f, 175, 2).1 < 100, "and its mark went with it")
        }
        em.undo()
        check(em.flattened?.width == 400 && em.doc.orientation == 0, "undo turns it back")
        em.flip(horizontally: true)
        if let f = em.flattened { check(pixel(f, 375, 25) == (0, 0, 0), "flipping mirrors the picture") }
        em.undo()
        for step in 0..<5 {
            switch step { case 0, 4: em.rotate(clockwise: true); case 1: em.flip(horizontally: false); case 2: em.rotate(clockwise: false); default: em.flip(horizontally: true) }
        }
        if let f = em.flattened, let box = em.doc.annotations.first?.box {
            check(pixel(f, Int(box.midX), Int(box.midY)) == (0, 0, 0), "after several turns and flips the mark still sits on the square")
        }
        let project = try? EditorProject.decode(em.projectData())
        check(project?.document.orientation == em.doc.orientation, "an editable copy keeps the turn")

        // Colours.
        let app = AppController(model: model, scratchFolder: tmp.appendingPathComponent("scratch6"))
        model.settings.colourFormat = .hex
        app.colourPicked(RGBA(0.125, 0.533, 0.949), previous: .white)
        check(pb.string(forType: .string) == "#2088F2", "a picked colour is copied in the chosen format")
        check(model.settings.recentColours.first == RGBA(0.125, 0.533, 0.949), "and kept in Recent Colours")
        check(Toast.lastShown?.detail.contains("Contrast with #FFFFFF") == true, "two picks show their contrast")
        let buf = PixelBuffer(squareImage())
        check(buf.colour(10, 10) == RGBA(0, 0, 0) && buf.colour(300, 100) == RGBA(1, 1, 1), "screen pixels read the right way up")
        let (avg, dark, light) = buf.stats(CGRect(x: 0, y: 0, width: 100, height: 50))
        check(abs(avg.r - 0.5) < 0.02 && dark == .black && light == .white, "an area's average, darkest and lightest colours")
        let titles = app.buildMenu().items.first { $0.title == "Tools" }?.submenu?.items.map(\.title) ?? []
        check(titles.contains("Pick a Colour") && titles.contains("Measure") && titles.contains("Recent Colours")
              && titles.contains("Make a QR Code…") && titles.contains("Image Tools…"), "Tools menu (\(titles))")

        // QR codes read back.
        if let qr = ImageTools.qrCode("https://grabwell.app/capture"),
           let r = try? TextRecognizer.recognize(qr, languages: [], readCodes: true) {
            check(TextRecognizer.text(r, keepLineBreaks: true) == "https://grabwell.app/capture", "a made QR code reads back")
        } else { check(false, "QR code made and read") }
        let wifi = QRContent.wifi(ssid: "Studio", password: "s3cret!", security: "WPA", hidden: false).payload
        if let qr = ImageTools.qrCode(wifi, correction: "H"), let r = try? TextRecognizer.recognize(qr, languages: [], readCodes: true) {
            check(TextRecognizer.text(r, keepLineBreaks: true) == wifi, "a Wi-Fi code reads back")
        }

        // Image tools.
        let a = testImage(width: 300, height: 100), b = testImage(width: 200, height: 150)
        let joined = ImageTools.combine([a, b], direction: .vertical, align: .centre, spacing: 10, background: .white)
        check(joined?.width == 300 && joined?.height == 260, "combine one under another")
        check(ImageTools.split(a, rows: 2, columns: 3).count == 6, "split into tiles")
        let tools = app.imageToolsWindow
        let shots = tmp.appendingPathComponent("tools")
        try? FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        let src = shots.appendingPathComponent("big.png")
        try? ImageTools.write(testImage(width: 3000, height: 1000), to: src, format: .png)
        tools.items = []
        tools.add([src])
        tools.maxSide = 1500
        tools.format = .jpeg
        let resized = tools.resizeAll()
        check(resized.first.flatMap { ImageTools.load($0) }.map { ($0.width, $0.height) }.map { $0 == (1500, 500) } == true
              && resized.first?.pathExtension == "jpg", "resize & convert writes a smaller JPEG next to the original")
        tools.rows = 2; tools.columns = 2
        check(tools.splitAll().count == 4, "split saves the tiles")
        // Remove background: a coloured object on a plain background.
        let ctx = ImageTools.context(600, 400)!
        ctx.setFillColor(CGColor(gray: 0.95, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
        ctx.setFillColor(CGColor(srgbRed: 0.9, green: 0.2, blue: 0.3, alpha: 1)); ctx.fillEllipse(in: CGRect(x: 200, y: 100, width: 200, height: 200))
        do {
            let cut = try ImageTools.removeBackground(ctx.makeImage()!)
            let corner = PixelBuffer(cut)
            check(corner.colour(5, 5).r < 0.05 && corner.colour(300, 200).r > 0.5, "remove background clears the background and keeps the subject")
        } catch {
            check(error.localizedDescription.contains("No clear subject"), "remove background explains when there is no subject (\(error.localizedDescription))")
        }
    }
}

/// Draws the windows into PNG files off screen, for checking their layout.
enum Snapshot {
    static func run(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let suite = "app.grabwell.capture.snapshot.\(getpid())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(defaults: defaults)
        let controller = AppController(model: model, scratchFolder: dir)
        func save<V: View>(_ view: V, _ name: String, width: CGFloat = 600) {
            let host = NSHostingView(rootView: view.frame(width: width).background(Color(nsColor: .windowBackgroundColor)))
            host.frame.size = host.fittingSize
            let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + ".png"))
        }
        save(VStack(alignment: .leading) { ScreenshotsPane(model: model) }.padding(16), "settings-screenshots")
        save(VStack(alignment: .leading) { TextPane(model: model) }.padding(16), "settings-text")
        save(VStack(alignment: .leading) { AutomationPane(model: model) }.padding(16), "settings-automation")
        save(VStack(alignment: .leading) { UploadsPane(model: model, controller: controller) }.padding(16), "settings-uploads", width: 700)
        save(VStack(alignment: .leading) { RecordingPane(model: model) }.padding(16), "settings-recording")
        let extras = AppModel(defaults: defaults)
        extras.settings.showCamera = true; extras.settings.showKeys = true; extras.settings.showClicks = true
        save(VStack(alignment: .leading) { RecordingPane(model: extras) }.padding(16), "settings-recording-extras")
        save(VStack(alignment: .leading) { HistoryPane(model: model, controller: controller) }.padding(16), "settings-history")
        save(VStack(alignment: .leading) { ShortcutsPane(model: model, controller: controller) }.padding(16), "settings-shortcuts")
        save(VStack(alignment: .leading) { GeneralPane(model: model, controller: controller) }.padding(16), "settings-general")
        save(WelcomeView(model: model, close: {}, settings: {}), "welcome", width: 520)
        let em = EditorModel(image: SelfTest.testImage(width: 1200, height: 700, text: "Grabwell Capture editor"), scale: 2)
        let ec = EditorWindowController(model: em, app: controller, handOn: nil)
        var arrow = em.newMark(.arrow, at: CGPoint(x: 400, y: 280)); arrow.points[1] = CGPoint(x: 250, y: 60)
        var box = em.newMark(.rectangle, at: CGPoint(x: 10, y: 8)); box.points[1] = CGPoint(x: 330, y: 50)
        var step = em.newMark(.counter, at: .zero); EditorModel.fitCounter(&step, around: CGPoint(x: 360, y: 60))
        var label = em.newMark(.text, at: CGPoint(x: 330, y: 250)); label.text = "Click here"; label.textBackground = true; EditorModel.fitText(&label)
        var hl = em.newMark(.highlighter, at: CGPoint(x: 20, y: 120)); hl.points += [CGPoint(x: 150, y: 120), CGPoint(x: 260, y: 122)]
        var blur = em.newMark(.blur, at: CGPoint(x: 420, y: 150)); blur.points[1] = CGPoint(x: 560, y: 220)
        em.doc.annotations = [box, arrow, step, label, hl, blur]
        em.selected = arrow.id
        em.tool = .arrow
        save(EditorView(model: em, controller: ec).frame(height: 520), "editor", width: 820)
        var bd = Backdrop(); bd.enabled = true; bd.watermark = "grabwell.app"
        em.doc.backdrop = bd
        em.showBeautify = true
        save(EditorView(model: em, controller: ec).frame(height: 620), "editor-beautify", width: 1100)
        let qr = QRWindowController(); qr.text = "https://grabwell.app"
        save(QRView(state: qr), "qr", width: 640)
        let it = ImageToolsWindowController()
        it.items = [.init(name: "Screenshot one.png", url: nil, image: SelfTest.testImage(width: 600, height: 300)),
                    .init(name: "Screenshot two.png", url: nil, image: SelfTest.testImage(width: 400, height: 300))]
        save(ImageToolsView(state: it).frame(height: 440), "image-tools", width: 640)
        if let f = em.flattened { try? ImageFile.encode(f, format: .png, quality: 1, scale: 2)?.write(to: dir.appendingPathComponent("editor-output.png")) }
        // Recording editor on a generated video with one noted click, a cut, a speed-up and a selected zoom.
        let take = dir.appendingPathComponent("take.mp4")
        if SelfTest.writeSynthetic(take, encoding: Encoding(codec: .h264, quality: 0.7, fps: 30, retina: false)) {
            var track = RecordingTrack(width: 640, height: 360)
            track.pointer = [.init(t: 0, x: 0.2, y: 0.5)]
            track.clicks = [.init(t: 0.9, x: 0.2, y: 0.5)]
            let store = RecordingDataStore(folder: dir.appendingPathComponent("recording-data"))
            store.save(RecordingSidecar(fileName: "take.mp4", track: track), for: take)
            let rm = RecordingEditorModel(url: take, store: store)
            var done = false
            Task { await rm.load(); done = true }
            SelfTest.wait(20) { done && !rm.thumbnails.isEmpty }
            rm.change { $0.cut(TimeSpan(1.3, 1.5)); $0.setSpeed(2, for: TimeSpan(1.6, 2)) }
            rm.selectedZoom = rm.edit.zooms.first?.id
            rm.seek(1.0)
            let rc = RecordingEditorWindowController(model: rm, app: controller)
            save(RecordingEditorView(model: rm, controller: rc).frame(height: 700), "recording-editor", width: 1100)
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("recording-data"))
            try? FileManager.default.removeItem(at: take)
        }
        print("Snapshots in \(dir.path)")
    }
}


/// A tiny web server on 127.0.0.1 for the upload checks: records each request and answers like a hosting service.
final class TestServer {
    struct Request { var method: String; var path: String; var headers: [String: String]; var body: Data }
    private var listener: NWListener?
    private let lock = NSLock()
    private var _requests: [Request] = []
    var requests: [Request] { lock.lock(); defer { lock.unlock() }; return _requests }

    func start() -> UInt16? {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: 0)
        guard let l = try? NWListener(using: params) else { return nil }
        let ready = DispatchSemaphore(value: 0)
        l.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        l.newConnectionHandler = { [weak self] c in
            c.start(queue: .global())
            self?.read(c, Data())
        }
        l.start(queue: .global())
        guard ready.wait(timeout: .now() + 5) == .success else { return nil }
        listener = l
        return l.port?.rawValue
    }

    func stop() { listener?.cancel() }

    private func read(_ c: NWConnection, _ buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, end, _ in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if let req = Self.parse(buf) {
                lock.lock(); _requests.append(req); lock.unlock()
                c.send(content: Self.answer(req), completion: .contentProcessed { _ in c.cancel() })
            } else if !end {
                read(c, buf)
            } else { c.cancel() }
        }
    }

    private static func parse(_ d: Data) -> Request? {
        guard let split = d.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: d[..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let first = head.first?.split(separator: " ") ?? []
        guard first.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in head.dropFirst() {
            if let c = line.firstIndex(of: ":") { headers[line[..<c].lowercased()] = line[line.index(after: c)...].trimmingCharacters(in: .whitespaces) }
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let body = d[split.upperBound...]
        guard body.count >= length else { return nil }
        return Request(method: String(first[0]), path: String(first[1]), headers: headers, body: Data(body.prefix(length)))
    }

    private static func answer(_ r: Request) -> Data {
        let (status, text): (String, String)
        if r.path == "/upload" { (status, text) = ("200 OK", #"{"data":{"link":"https://i.example.com/abc.png","deletehash":"del1"}}"#) }
        else if r.path.hasPrefix("/short") { (status, text) = ("200 OK", "https://sho.rt/x\n") }
        else if r.path == "/fail" { (status, text) = ("403 Forbidden", #"{"error":"bad key"}"#) }
        else if r.method == "PUT" { (status, text) = ("200 OK", "") }
        else { (status, text) = ("404 Not Found", "") }
        return Data("HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(text.utf8.count)\r\nConnection: close\r\n\r\n\(text)".utf8)
    }
}
