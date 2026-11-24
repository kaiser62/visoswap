import AVFoundation
import Foundation

/// What the New Project screen shows about a picked video, and the inputs of the size estimate.
struct VideoInfo: Equatable, Sendable {
    var fileURL: URL
    var displayName: String
    var duration: Double
    /// Display size after the track's rotation (a portrait clip is taller than wide).
    var width: Int
    var height: Int
    var bytes: Int64
    var codec: String
    var frameRate: Double
    var isHDR: Bool
    var hasAudio: Bool

    var resolutionLabel: String { "\(width)×\(height)" }

    /// Read the properties of a local video file.
    static func inspect(_ url: URL, displayName: String? = nil) async throws -> VideoInfo {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw VideoCompressor.Failure.noVideoTrack
        }
        let natural = try await video.load(.naturalSize)
        let transform = try await video.load(.preferredTransform)
        let size = natural.applying(transform)
        let rate = try await video.load(.nominalFrameRate)
        let formats = try await video.load(.formatDescriptions)
        let characteristics = try await video.load(.mediaCharacteristics)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let bytes = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        return VideoInfo(
            fileURL: url,
            displayName: displayName ?? url.lastPathComponent,
            duration: duration.isFinite ? duration : 0,
            width: Int(abs(size.width).rounded()),
            height: Int(abs(size.height).rounded()),
            bytes: bytes,
            codec: formats.first.map { Self.codecName(CMFormatDescriptionGetMediaSubType($0)) } ?? "video",
            frameRate: Double(rate),
            isHDR: characteristics.contains(.containsHDRVideo),
            hasAudio: !audio.isEmpty)
    }

    private static func codecName(_ code: FourCharCode) -> String {
        switch code {
        case kCMVideoCodecType_HEVC: "HEVC"
        case kCMVideoCodecType_H264: "H.264"
        case kCMVideoCodecType_AppleProRes422, kCMVideoCodecType_AppleProRes4444: "ProRes"
        default: "video"
        }
    }
}
