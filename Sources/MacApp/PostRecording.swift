import AVFoundation
import AppKit
import CaptureCore
import UniformTypeIdentifiers

/// What happens to a recording file after the recorder stops: crash-safe MOV rewritten as a fast-start MP4, GIFs,
/// recovering recordings that were cut short, and disk space.
enum PostRecording {
    /// Free space on the disk holding `url` (bytes), counting space macOS can free up for important files.
    static func freeSpace(at url: URL) -> Int64 {
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 { probe.deleteLastPathComponent() }
        let v = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        return v?.volumeAvailableCapacityForImportantUsage ?? Int64(v?.volumeAvailableCapacity ?? Int.max)
    }

    /// Copies the picture and sound into an MP4 without re-encoding (seconds even for long recordings).
    static func remux(_ source: URL, to target: URL) async throws {
        let asset = AVURLAsset(url: source)
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw RecorderError.message(L("The recording couldn't be turned into an MP4 file."))
        }
        try? FileManager.default.removeItem(at: target)
        export.outputURL = target
        export.outputFileType = .mp4
        export.shouldOptimizeForNetworkUse = true
        await export.export()
        if export.status != .completed {
            throw export.error ?? RecorderError.message(L("The recording couldn't be turned into an MP4 file."))
        }
    }

    /// An animated GIF of a video (looping), at the chosen frame rate and width.
    static func gif(from video: URL, to target: URL, options: GIFOptions, progress: @escaping (Double) -> Void = { _ in }) async throws {
        let asset = AVURLAsset(url: video)
        let duration = try await asset.load(.duration).seconds
        let times = options.frameTimes(duration: duration)
        guard !times.isEmpty else { throw RecorderError.message(L("The recording is empty.")) }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 60)
        if options.maxWidth > 0 { gen.maximumSize = CGSize(width: options.maxWidth, height: options.maxWidth * 4) }
        guard let dest = CGImageDestinationCreateWithURL(target as CFURL, UTType.gif.identifier as CFString, times.count, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let frameProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: options.frameDelay,
                                                          kCGImagePropertyGIFUnclampedDelayTime: options.frameDelay]] as CFDictionary
        var last: CGImage?
        for (i, t) in times.enumerated() {
            try Task.checkCancellation()
            // A still screen gives the same picture again; reuse the last one if a frame can't be made.
            let img = (try? await gen.image(at: CMTime(seconds: t, preferredTimescale: 600)).image) ?? last
            if let img { CGImageDestinationAddImage(dest, img, frameProps); last = img }
            progress(Double(i + 1) / Double(times.count))
        }
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }

    /// Recordings cut short by a crash or power cut (still in their crash-safe form), renamed so they can be found.
    @discardableResult
    static func recoverPartials(in folder: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var out: [URL] = []
        for f in items {
            guard let name = PartialRecording.recoveredName(f.lastPathComponent) else { continue }
            let target = FileNaming.uniqueURL(folder: folder, name: (name as NSString).deletingPathExtension, ext: "mov")
            if (try? FileManager.default.moveItem(at: f, to: target)) != nil { out.append(target) }
        }
        return out
    }
}
