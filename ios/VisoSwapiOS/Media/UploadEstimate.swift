import Foundation

/// Deterministic size estimate for an upload: duration x (video + audio bitrate) / 8 x 1.02 for the
/// transcoded options, the file size itself for Original. Pure so it can be tested without media.
enum UploadEstimate {
    /// Tunnels (Cloudflare) reject request bodies over 100 MB; stay below it.
    static let tunnelCapBytes: Int64 = 95_000_000

    static func bytes(quality: UploadQuality, duration: Double, sourceBytes: Int64) -> Int64 {
        guard let video = quality.videoBitrate else { return sourceBytes }
        let seconds = max(duration, 0)
        let bits = Double(video + UploadQuality.audioBitrate)
        return Int64((seconds * bits / 8 * 1.02).rounded())
    }

    /// Longest clip, in seconds, that still fits under `cap` at this quality. Nil for Original.
    static func maxDuration(quality: UploadQuality, cap: Int64) -> Double? {
        guard let video = quality.videoBitrate else { return nil }
        let bytesPerSecond = Double(video + UploadQuality.audioBitrate) / 8 * 1.02
        return Double(cap) / bytesPerSecond
    }

    /// Output dimensions: scale so the short edge equals the target, never upscale, keep both even.
    static func outputSize(width: Int, height: Int, quality: UploadQuality) -> (width: Int, height: Int) {
        guard let target = quality.shortEdge, width > 0, height > 0 else { return (width, height) }
        let short = min(width, height)
        let scale = short > target ? Double(target) / Double(short) : 1
        func even(_ v: Double) -> Int { max(2, Int((v / 2).rounded()) * 2) }
        return (even(Double(width) * scale), even(Double(height) * scale))
    }
}
