import Foundation

/// Sorted index of completed generated frames. Port of frontend/src/lib/frameindex.ts.
/// Lookups never return a future frame: playback falls back to the original video
/// when nothing at-or-before the playhead exists.
public struct FrameIndexEntry: Hashable, Sendable {
    public var timestamp: Double
    public var url: String
    public init(timestamp: Double, url: String) { self.timestamp = timestamp; self.url = url }
}

public struct FrameIndex: Sendable {
    public private(set) var entries: [FrameIndexEntry] = []
    public init() {}
    public var isEmpty: Bool { entries.isEmpty }
    public var count: Int { entries.count }

    public init(response: FramesIndexResponse) {
        entries = response.frames.compactMap { f in
            guard f.status == "completed", let url = f.url else { return nil }
            return FrameIndexEntry(timestamp: f.timestamp, url: url)
        }.sorted { $0.timestamp < $1.timestamp }
    }

    /// Last entry with timestamp <= t, or nil.
    public func atOrBefore(_ t: Double) -> FrameIndexEntry? {
        var lo = 0, hi = entries.count - 1, best = -1
        while lo <= hi {
            let mid = lo + (hi - lo) / 2
            if entries[mid].timestamp <= t { best = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return best == -1 ? nil : entries[best]
    }

    /// Up to `count` entries strictly after t, for prefetching.
    public func after(_ t: Double, count: Int) -> [FrameIndexEntry] {
        var lo = 0, hi = entries.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if entries[mid].timestamp <= t { lo = mid + 1 } else { hi = mid }
        }
        return Array(entries[lo..<min(entries.count, lo + count)])
    }

    /// Insert or replace by exact timestamp, keeping order.
    public mutating func upsert(_ entry: FrameIndexEntry) {
        var lo = 0, hi = entries.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if entries[mid].timestamp < entry.timestamp { lo = mid + 1 } else { hi = mid }
        }
        if lo < entries.count && entries[lo].timestamp == entry.timestamp {
            entries[lo] = entry
        } else {
            entries.insert(entry, at: lo)
        }
    }
}
