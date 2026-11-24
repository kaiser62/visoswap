import Foundation
import VisoSwapCore

extension FrameIndex {
    /// Seconds of generated frames contiguous with the playhead: how far ahead playback can run before
    /// it reaches ungenerated video. `maxGap` is the largest spacing still counted as contiguous.
    func bufferAhead(from t: Double, maxGap: Double) -> Double {
        var last = t
        // First entry strictly after t (entries are sorted).
        var lo = 0, hi = entries.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if entries[mid].timestamp <= t { lo = mid + 1 } else { hi = mid }
        }
        // The playhead must itself be covered: a frame at or before it within one gap.
        if lo > 0, t - entries[lo - 1].timestamp > maxGap { return 0 }
        if lo == 0 && (entries.first.map { $0.timestamp - t > maxGap } ?? true) { return 0 }
        var i = lo
        while i < entries.count, entries[i].timestamp - last <= maxGap {
            last = entries[i].timestamp
            i += 1
        }
        return max(0, last - t)
    }

    /// Runs of generated frames as `start...end`, for the scrubber. Frames closer than `maxGap` join a run.
    func coverageRanges(maxGap: Double) -> [ClosedRange<Double>] {
        guard var start = entries.first?.timestamp else { return [] }
        var end = start
        var out: [ClosedRange<Double>] = []
        for e in entries.dropFirst() {
            if e.timestamp - end <= maxGap { end = e.timestamp } else { out.append(start...end); start = e.timestamp; end = start }
        }
        out.append(start...end)
        return out
    }
}
