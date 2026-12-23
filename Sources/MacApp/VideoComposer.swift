import AVFoundation
import AppKit
import CaptureCore
import CoreImage

/// Turns a recording plus its edits into something AVFoundation can play and export: the kept pieces joined at
/// their speeds, and every frame cropped, zoomed and placed on its background. The same description drives the
/// editor's preview, still frames and the exported file, so what is exported is what was previewed.
final class VideoComposer {
    let asset: AVURLAsset
    let video: AVAssetTrack
    let audio: [AVAssetTrack]
    /// The recording's size in pixels, and in points.
    let pixels: CGSize
    let points: CGSize
    let fps: Int
    /// A frame from the recording, for a background colour that matches it.
    let sample: CGImage?

    struct Built {
        let composition: AVMutableComposition
        let videoComposition: AVVideoComposition
        let audioMix: AVAudioMix?
        let renderSize: CGSize
    }

    static func load(_ url: URL, track: RecordingTrack?) async throws -> VideoComposer {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let v = try await asset.loadTracks(withMediaType: .video).first else {
            throw RecorderError.message(L("That file has no video in it."))
        }
        let a = try await asset.loadTracks(withMediaType: .audio)
        let natural = try await v.load(.naturalSize)
        let rate = try await v.load(.nominalFrameRate)
        // Points: from the track noted while recording; otherwise Retina-sized pictures are taken as 2×.
        var pts = natural
        if let t = track, t.width > 0 { pts = CGSize(width: t.width, height: natural.height * t.width / natural.width) }
        else if natural.width > 1920 { pts = CGSize(width: natural.width / 2, height: natural.height / 2) }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 320, height: 320)
        let sample = try? await gen.image(at: .zero).image
        return VideoComposer(asset: asset, video: v, audio: a, pixels: natural, points: pts,
                             fps: rate > 1 ? min(60, Int(rate.rounded())) : 30, sample: sample)
    }

    private init(asset: AVURLAsset, video: AVAssetTrack, audio: [AVAssetTrack], pixels: CGSize, points: CGSize, fps: Int, sample: CGImage?) {
        self.asset = asset; self.video = video; self.audio = audio; self.pixels = pixels; self.points = points; self.fps = fps; self.sample = sample
    }

    var pixelScale: CGFloat { points.width > 0 ? pixels.width / points.width : 1 }

    /// The finished picture: canvas size in pixels (even numbers), where the video sits on it (pixels, top-left
    /// origin), and the final size after any exact social-media size.
    func layout(_ edit: RecordingEdit) -> (canvas: CGSize, content: CGRect, final: CGSize) {
        let (cw, ch) = edit.croppedSize((Double(points.width), Double(points.height)))
        let (canvasPt, contentPt) = edit.backdrop.layout(content: CGSize(width: cw, height: ch))
        let s = pixelScale
        let canvas = CGSize(width: (canvasPt.width * s).rounded(), height: (canvasPt.height * s).rounded())
        let content = CGRect(x: contentPt.minX * s, y: contentPt.minY * s, width: contentPt.width * s, height: contentPt.height * s)
        var final = canvas
        if edit.backdrop.enabled, let target = edit.backdrop.ratio.pixelSize { final = target }
        final = CGSize(width: max(2, Int(final.width) / 2 * 2), height: max(2, Int(final.height) / 2 * 2))
        return (canvas, content, final)
    }

    func build(_ edit: RecordingEdit, track: RecordingTrack?) throws -> Built {
        let comp = AVMutableComposition()
        guard let cv = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw RecorderError.message(L("Couldn't prepare the video."))
        }
        let audioPairs: [(AVAssetTrack, AVMutableCompositionTrack)] = edit.muted ? [] : audio.compactMap { a in
            comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid).map { (a, $0) }
        }
        var cursor = CMTime.zero
        for p in edit.pieces {
            let range = CMTimeRange(start: CMTime(seconds: p.span.start, preferredTimescale: 6000),
                                    end: CMTime(seconds: p.span.end, preferredTimescale: 6000))
            try cv.insertTimeRange(range, of: video, at: cursor)
            for (a, ca) in audioPairs { try? ca.insertTimeRange(range, of: a, at: cursor) }
            var length = range.duration
            if abs(p.speed - 1) > 0.001 {
                let scaled = CMTimeMultiplyByFloat64(range.duration, multiplier: 1 / p.speed)
                let at = CMTimeRange(start: cursor, duration: range.duration)
                cv.scaleTimeRange(at, toDuration: scaled)
                for (_, ca) in audioPairs { ca.scaleTimeRange(at, toDuration: scaled) }
                length = scaled
            }
            cursor = cursor + length
        }

        let (canvas, content, final) = layout(edit)
        let layers = edit.backdrop.enabled ? makeLayers(edit.backdrop, canvas: canvas, content: content) : nil
        let px = pixels, editCopy = edit, trackCopy = track
        let flipY = { (r: CGRect, h: CGFloat) in CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height) }
        let contentCI = flipY(content, canvas.height)
        let finalScale = final.width / max(1, canvas.width)
        let vc = AVMutableVideoComposition(asset: comp) { request in
            let src = request.sourceImage
            let t = editCopy.sourceTime(output: request.compositionTime.seconds)
            // Crop (fractions, top-left) → pixels in Core Image's bottom-left space.
            let c = editCopy.crop ?? [0, 0, 1, 1]
            let crop = CGRect(x: c[0] * px.width, y: (1 - c[1] - c[3]) * px.height, width: c[2] * px.width, height: c[3] * px.height)
            let z = editCopy.zoom(at: t, track: trackCopy)
            let v = RecordingEdit.visible(scale: z.scale, x: z.x, y: z.y)
            let shown = CGRect(x: crop.minX + v.x * crop.width, y: crop.minY + (1 - v.y - v.h) * crop.height,
                               width: v.w * crop.width, height: v.h * crop.height)
            var img = src.cropped(to: shown)
                .transformed(by: CGAffineTransform(translationX: -shown.minX, y: -shown.minY))
                .transformed(by: CGAffineTransform(scaleX: contentCI.width / shown.width, y: contentCI.height / shown.height))
                .transformed(by: CGAffineTransform(translationX: contentCI.minX, y: contentCI.minY))
            if let layers {
                img = img.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: layers.background,
                                                                          kCIInputMaskImageKey: layers.mask])
                img = layers.overlay.composited(over: img)
            }
            img = img.cropped(to: CGRect(origin: .zero, size: canvas))
            if abs(finalScale - 1) > 0.001 { img = img.transformed(by: CGAffineTransform(scaleX: finalScale, y: finalScale)) }
            request.finish(with: img.cropped(to: CGRect(origin: .zero, size: final)), context: nil)
        }
        vc.renderSize = final
        vc.frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))

        var mix: AVMutableAudioMix?
        if !audioPairs.isEmpty, abs(edit.volume - 1) > 0.001 {
            let m = AVMutableAudioMix()
            m.inputParameters = audioPairs.map { _, ca in
                let p = AVMutableAudioMixInputParameters(track: ca)
                p.setVolume(Float(edit.volume), at: .zero)
                return p
            }
            mix = m
        }
        return Built(composition: comp, videoComposition: vc, audioMix: mix, renderSize: final)
    }

    /// The background (with the video's shadow), the rounded shape the video is shown through, and the border and
    /// watermark on top, drawn once per change with the screenshot editor's drawing.
    private func makeLayers(_ b: Backdrop, canvas: CGSize, content: CGRect) -> (background: CIImage, mask: CIImage, overlay: CIImage)? {
        let s = pixelScale
        let blank = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        guard let base = sample ?? blank else { return nil }
        let renderer = EditorRenderer(base: base, scale: 1)
        let canvasPt = CGSize(width: canvas.width / s, height: canvas.height / s)
        let contentPt = CGRect(x: content.minX / s, y: content.minY / s, width: content.width / s, height: content.height / s)
        func draw(_ body: (CGContext) -> Void) -> CIImage? {
            let w = Int(canvas.width), h = Int(canvas.height)
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: s, y: -s)
            renderer.withAppKit(ctx) { body(ctx) }
            return ctx.makeImage().map { CIImage(cgImage: $0) }
        }
        guard let bg = draw({ renderer.drawBackground(b, canvas: canvasPt, content: contentPt, ctx: $0) }),
              let mask = draw({ ctx in
                  ctx.setFillColor(.black); ctx.fill(CGRect(origin: .zero, size: canvasPt))
                  ctx.addPath(renderer.contentShape(b, contentPt)); ctx.setFillColor(.white); ctx.fillPath()
              }),
              let over = draw({ renderer.drawOverlay(b, canvas: canvasPt, content: contentPt, ctx: $0) }) else { return nil }
        return (bg, mask, over)
    }

    /// A still picture of the finished video at `output` seconds.
    static func still(_ built: Built, at output: Double) async throws -> CGImage {
        let gen = AVAssetImageGenerator(asset: built.composition)
        gen.videoComposition = built.videoComposition
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        return try await gen.image(at: CMTime(seconds: output, preferredTimescale: 6000)).image
    }
}

/// Writes the finished video with the same small-file settings as recordings.
final class VideoExporter {
    private var reader: AVAssetReader?
    private var writer: AVAssetWriter?
    private(set) var cancelled = false

    func cancel() {
        cancelled = true
        reader?.cancelReading()
        writer?.cancelWriting()
    }

    func export(_ built: Built, duration: Double, to output: URL, encoding: Encoding, container: VideoContainer,
                progress: @escaping (Double) -> Void) async throws {
        let comp = built.composition
        let reader = try AVAssetReader(asset: comp)
        let videoOut = AVAssetReaderVideoCompositionOutput(videoTracks: comp.tracks(withMediaType: .video), videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        videoOut.videoComposition = built.videoComposition
        videoOut.alwaysCopiesSampleData = false
        reader.add(videoOut)
        try? FileManager.default.removeItem(at: output)
        let writer = try AVAssetWriter(outputURL: output, fileType: VideoSettings.fileType(container))
        writer.shouldOptimizeForNetworkUse = container == .mp4
        let w = Int(built.renderSize.width), h = Int(built.renderSize.height)
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: VideoSettings.video(encoding, width: w, height: h))
        videoIn.expectsMediaDataInRealTime = false
        writer.add(videoIn)

        var audioPair: (AVAssetReaderAudioMixOutput, AVAssetWriterInput)?
        let audioTracks = comp.tracks(withMediaType: .audio)
        if !audioTracks.isEmpty {
            let out = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
            ])
            out.audioMix = built.audioMix
            out.audioTimePitchAlgorithm = .spectral
            reader.add(out)
            let inp = AVAssetWriterInput(mediaType: .audio, outputSettings: VideoSettings.audio())
            inp.expectsMediaDataInRealTime = false
            writer.add(inp)
            audioPair = (out, inp)
        }
        self.reader = reader
        self.writer = writer
        guard reader.startReading() else { throw reader.error ?? RecorderError.message(L("Couldn't read the recording.")) }
        guard writer.startWriting() else { throw writer.error ?? RecorderError.message(L("Couldn't write the new file.")) }
        writer.startSession(atSourceTime: .zero)
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await Shrinker.pump(videoOut, into: videoIn, label: "export.video", time: { sb in
                    let t = CMSampleBufferGetPresentationTimeStamp(sb).seconds
                    if duration > 0 { progress(min(1, t / duration)) }
                    return t
                }, minGap: 0)
            }
            if let (out, inp) = audioPair {
                group.addTask { await Shrinker.pump(out, into: inp, label: "export.audio", time: nil, minGap: 0) }
            }
        }
        if cancelled { try? FileManager.default.removeItem(at: output); throw CancellationError() }
        if reader.status == .failed { writer.cancelWriting(); throw reader.error ?? RecorderError.message(L("Reading failed.")) }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? RecorderError.message(L("Writing failed.")) }
        progress(1)
    }

    typealias Built = VideoComposer.Built
}
