// Encoder trial: re-encodes the first N seconds of a screen recording with the Mac's hardware encoder at several
// settings and prints the resulting sizes, to choose Grabwell Capture's recording presets.
// Usage: swift scripts/encoder-trial.swift <input.mov> <outdir> [seconds]
import AVFoundation
import VideoToolbox

let args = CommandLine.arguments
let input = URL(fileURLWithPath: args[1]), outDir = URL(fileURLWithPath: args[2])
let seconds = Double(args.count > 3 ? args[3] : "120")!

struct Trial { let name: String; let codec: AVVideoCodecType; let scale: Double; let fps: Double; let props: [String: Any] }
let trials: [Trial] = [
    Trial(name: "hevc-q050-1x-30", codec: .hevc, scale: 0.5, fps: 30, props: [AVVideoQualityKey: 0.50]),
    Trial(name: "hevc-q065-1x-30", codec: .hevc, scale: 0.5, fps: 30, props: [AVVideoQualityKey: 0.65]),
    Trial(name: "hevc-q065-2x-30", codec: .hevc, scale: 1.0, fps: 30, props: [AVVideoQualityKey: 0.65]),
    Trial(name: "h264-q065-1x-30", codec: .h264, scale: 0.5, fps: 30, props: [AVVideoQualityKey: 0.65]),
    Trial(name: "hevc-abr2m-1x-30", codec: .hevc, scale: 0.5, fps: 30, props: [AVVideoAverageBitRateKey: 2_000_000]),
]

func run(_ t: Trial) async throws {
    let asset = AVURLAsset(url: input)
    let track = try await asset.loadTracks(withMediaType: .video)[0]
    let size = try await track.load(.naturalSize)
    let w = Int((size.width * t.scale) / 2) * 2, h = Int((size.height * t.scale) / 2) * 2
    let reader = try AVAssetReader(asset: asset)
    reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: seconds, preferredTimescale: 600))
    let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
    reader.add(out)
    let url = outDir.appendingPathComponent(t.name + ".mp4")
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    var props = t.props
    props[AVVideoExpectedSourceFrameRateKey] = t.fps
    props[AVVideoMaxKeyFrameIntervalDurationKey] = 4
    props[AVVideoAllowFrameReorderingKey] = true
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: t.codec, AVVideoWidthKey: w, AVVideoHeightKey: h,
        AVVideoCompressionPropertiesKey: props])
    input.expectsMediaDataInRealTime = false
    writer.add(input)
    reader.startReading(); writer.startWriting(); writer.startSession(atSourceTime: .zero)
    let started = Date()
    var lastKept = -1.0, frames = 0
    while let sample = out.copyNextSampleBuffer() {
        let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
        if pts - lastKept < (1.0 / t.fps) - 0.001 { continue }   // drop to the target frame rate
        lastKept = pts
        while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 2_000_000) }
        input.append(sample); frames += 1
    }
    input.markAsFinished()
    await writer.finishWriting()
    if writer.status != .completed { print(t.name, "FAILED", writer.error ?? "?"); return }
    let bytes = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as! NSNumber).doubleValue
    let mbps = bytes * 8 / seconds / 1e6
    print(String(format: "%-18@ %4dx%-4d %5d frames  %7.1f MB  %5.2f Mbit/s  → %6.0f MB per 28.5 min  (%.0f s)",
                 t.name as NSString, w, h, frames, bytes / 1e6, mbps, bytes / seconds * 1709 / 1e6, Date().timeIntervalSince(started)))
}

let sem = DispatchSemaphore(value: 0)
Task {
    for t in trials { do { try await run(t) } catch { print(t.name, "ERROR", error) } }
    sem.signal()
}
sem.wait()
