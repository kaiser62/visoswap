import Foundation
import VisoSwapCore

/// Decides which generated frames to keep warm ahead of the playhead. Mirrors
/// `frontend/src/lib/prefetch.ts`: about 4 s of already generated frames, fetched with up to 16
/// requests in flight, because per-frame round trips through a tunnel are far too slow one at a time
/// (measured: 1-8 frames/s sequential, 33-110 frames/s with 16 parallel).
///
/// The count is also capped so the decoded frames fit the fetcher's memory budget; without that the
/// cache would evict look-ahead frames before they are shown.
struct FramePrefetchPlanner: Equatable, Sendable {
    /// Seconds of generated frames to keep ahead of the playhead (web: `PREFETCH_SECONDS`).
    var seconds: Double = 4
    /// Requests in flight (web: `PREFETCH_CONCURRENCY`).
    static let concurrency = 16
    /// Hard ceiling on frames planned, whatever the frame step.
    var maxFrames = 160
    /// Decoded bytes per frame and the total the fetcher may hold.
    var frameBytes = 960 * 540 * 4
    var budgetBytes = 180 << 20

    /// Longest edge frames are decoded at (the fetcher downsamples to this).
    static let maxPixelSize = 960

    /// Decoded size of one frame for a video of `width` x `height`, after downsampling.
    static func decodedBytes(width: Int?, height: Int?) -> Int {
        let w = Double(width ?? 1280), h = Double(height ?? 720)
        let longest = max(w, h, 1)
        let scale = min(1, Double(maxPixelSize) / longest)
        return max(Int(w * scale) * Int(h * scale) * 4, 4)
    }

    /// Frames to plan for a given spacing between generated frames.
    func count(frameStep: Double) -> Int {
        let wanted = Int((seconds / max(frameStep, 0.001)).rounded(.up))
        let byBudget = max(budgetBytes / max(frameBytes, 1), 3)
        return max(3, min(wanted, maxFrames, byBudget))
    }

    /// The entries to prefetch for playhead `t`: the next `count` completed frames after it.
    func plan(index: FrameIndex, playhead t: Double, frameStep: Double) -> [FrameIndexEntry] {
        index.after(t, count: count(frameStep: frameStep))
    }
}
