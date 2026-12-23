import AVFoundation
import AppKit
import CaptureCore
import SwiftUI

/// Shrink a Video: re-encodes an existing recording (for example one made with macOS's own screen recorder) with
/// the same hardware encoder and quality target as our recordings. A Retina screen recording comes down to about
/// a tenth of its size; the original is kept.
final class Shrinker {
    struct Result { let output: URL; let before: Int64; let after: Int64 }

    private var reader: AVAssetReader?
    private var writer: AVAssetWriter?
    private(set) var cancelled = false

    func cancel() {
        cancelled = true
        reader?.cancelReading()
        writer?.cancelWriting()
    }

    /// Point size for Retina-sized sources unless the encoding keeps every pixel: anything wider than 1920 pixels
    /// is halved.
    static func outputSize(source: CGSize, encoding: Encoding) -> (Int, Int) {
        let f: CGFloat = !encoding.retina && source.width > 1920 ? 0.5 : 1
        return (max(2, Int(source.width * f) / 2 * 2), max(2, Int(source.height * f) / 2 * 2))
    }

    func shrink(_ input: URL, to output: URL, encoding: Encoding, container: VideoContainer,
                progress: @escaping (Double) -> Void) async throws -> Result {
        let asset = AVURLAsset(url: input)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw RecorderError.message(L("That file has no video in it."))
        }
        let duration = try await asset.load(.duration).seconds
        let natural = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let (w, h) = Shrinker.outputSize(source: natural, encoding: encoding)

        let reader = try AVAssetReader(asset: asset)
        let videoOut = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
        ])
        videoOut.alwaysCopiesSampleData = false
        reader.add(videoOut)

        try? FileManager.default.removeItem(at: output)
        let writer = try AVAssetWriter(outputURL: output, fileType: VideoSettings.fileType(container))
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: VideoSettings.video(encoding, width: w, height: h))
        videoIn.transform = transform
        videoIn.expectsMediaDataInRealTime = false
        writer.add(videoIn)

        var audioPairs: [(AVAssetReaderTrackOutput, AVAssetWriterInput)] = []
        for a in try await asset.loadTracks(withMediaType: .audio) {
            let desc = try await a.load(.formatDescriptions).first
            let asbd = desc.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
            let rate = asbd?.mSampleRate ?? 48_000, channels = min(Int(asbd?.mChannelsPerFrame ?? 2), 2)
            let out = AVAssetReaderTrackOutput(track: a, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
            ])
            reader.add(out)
            let inp = AVAssetWriterInput(mediaType: .audio, outputSettings: VideoSettings.audio(sampleRate: rate, channels: channels))
            inp.expectsMediaDataInRealTime = false
            writer.add(inp)
            audioPairs.append((out, inp))
        }

        self.reader = reader
        self.writer = writer
        guard reader.startReading() else { throw reader.error ?? RecorderError.message(L("Couldn't read that file.")) }
        guard writer.startWriting() else { throw writer.error ?? RecorderError.message(L("Couldn't write the new file.")) }
        writer.startSession(atSourceTime: .zero)

        let minGap = 1.0 / Double(encoding.fps) - 0.001
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                // Frames closer together than the target frame rate are dropped.
                await Shrinker.pump(videoOut, into: videoIn, label: "video", time: { sb in
                    let t = CMSampleBufferGetPresentationTimeStamp(sb).seconds
                    if duration > 0 { progress(min(1, t / duration)) }
                    return t
                }, minGap: minGap)
            }
            for (i, (out, inp)) in audioPairs.enumerated() {
                group.addTask { await Shrinker.pump(out, into: inp, label: "audio\(i)", time: nil, minGap: 0) }
            }
        }
        if cancelled {
            try? FileManager.default.removeItem(at: output)
            throw CancellationError()
        }
        if reader.status == .failed { writer.cancelWriting(); throw reader.error ?? RecorderError.message(L("Reading failed.")) }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? RecorderError.message(L("Writing failed.")) }
        progress(1)
        return Result(output: output, before: Shrinker.size(input), after: Shrinker.size(output))
    }

    /// Moves samples from a reader output to a writer input as fast as the writer takes them.
    static func pump(_ out: AVAssetReaderOutput, into inp: AVAssetWriterInput, label: String,
                             time: ((CMSampleBuffer) -> Double)?, minGap: Double) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            var last = -Double.infinity
            var finished = false
            inp.requestMediaDataWhenReady(on: DispatchQueue(label: "shrink.\(label)")) {
                while inp.isReadyForMoreMediaData && !finished {
                    guard let sb = out.copyNextSampleBuffer() else {
                        finished = true
                        inp.markAsFinished()
                        c.resume()
                        return
                    }
                    if let time {
                        let t = time(sb)
                        if t - last < minGap { continue }
                        last = t
                    }
                    if !inp.append(sb) {
                        finished = true
                        inp.markAsFinished()
                        c.resume()
                        return
                    }
                }
            }
        }
    }

    static func size(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
    }

    /// "Name (small).mp4" next to the original (or "Name (small) 2.mp4"…).
    static func outputURL(for input: URL, container: VideoContainer) -> URL {
        FileNaming.uniqueURL(folder: input.deletingLastPathComponent(),
                             name: input.deletingPathExtension().lastPathComponent + " (small)", ext: container.fileExtension)
    }
}

/// The small window that shows a shrink in progress.
final class ShrinkWindow: ObservableObject {
    @Published var fileName = ""
    @Published var progress = 0.0
    @Published var note = ""
    private var window: NSWindow?
    var onCancel: () -> Void = {}

    func show() {
        if System.selfTest { return }
        if window == nil {
            let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 420, height: 130), styleMask: [.titled, .closable],
                             backing: .buffered, defer: false)
            w.title = L("Shrink a Video")
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: ShrinkView(state: self))
            w.center()
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func close() { window?.orderOut(nil) }
}

private struct ShrinkView: View {
    @ObservedObject var state: ShrinkWindow
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(state.fileName).font(.headline).lineLimit(1).truncationMode(.middle)
            ProgressView(value: state.progress)
            HStack {
                Text(state.note).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button(L("Cancel")) { state.onCancel() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
