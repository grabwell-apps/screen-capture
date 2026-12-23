import AVFoundation
import CaptureCore

/// Writer settings shared by the recorder and Shrink Video. The quality target (not a bit rate) is what keeps
/// screen recordings small: still parts of the screen cost almost nothing.
enum VideoSettings {
    static func video(_ e: Encoding, width: Int, height: Int) -> [String: Any] {
        [
            AVVideoCodecKey: e.codec == .hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoQualityKey: e.quality,
                AVVideoExpectedSourceFrameRateKey: e.fps,
                AVVideoMaxKeyFrameIntervalDurationKey: 4,
                AVVideoAllowFrameReorderingKey: true,
            ] as [String: Any],
        ]
    }

    static func audio(sampleRate: Double = 48_000, channels: Int = 2) -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: min(max(channels, 1), 2),
            AVEncoderBitRateKey: channels == 1 ? 96_000 : 128_000,
        ]
    }

    static func fileType(_ c: VideoContainer) -> AVFileType { c == .mp4 ? .mp4 : .mov }
}
