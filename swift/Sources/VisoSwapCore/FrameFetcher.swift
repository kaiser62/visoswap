import Foundation
import CoreGraphics
import ImageIO

/// Fetches generated frames, decodes them off the caller's thread and caches the decoded `CGImage`.
///
/// Frames are immutable per URL (the backend serves them `immutable`, the `?v=` query versions them),
/// so the path string is a safe cache key. Concurrent requests for the same path share one fetch, and
/// at most `maxConcurrent` fetches run at once; the rest wait their turn and drop out when cancelled.
///
/// Synchronous `cached(_:)` lookups are safe from any thread (render paths use them), which is why this
/// is a locked class and not an actor.
public final class FrameFetcher: @unchecked Sendable {
    private final class Entry {
        let task: Task<CGImage?, Never>
        let token: UUID
        init(_ t: Task<CGImage?, Never>, token: UUID) { task = t; self.token = token }
    }

    private let client: any APIClientProtocol
    private let cache = NSCache<NSString, CGImage>()
    private let limiter: Limiter
    private let maxPixelSize: Int?
    private let lock = NSLock()
    private var inflight: [String: Entry] = [:]

    /// - Parameters:
    ///   - maxConcurrent: simultaneous HTTP fetches (the plan uses 4).
    ///   - memoryBudget: decoded-image budget in bytes; the cache evicts by pixel cost.
    ///   - maxPixelSize: downsample frames so the longest edge is at most this (nil keeps full size).
    public init(client: any APIClientProtocol, maxConcurrent: Int = 4,
                memoryBudget: Int = 150 << 20, maxPixelSize: Int? = nil) {
        self.client = client
        self.limiter = Limiter(maxConcurrent)
        self.maxPixelSize = maxPixelSize
        cache.totalCostLimit = memoryBudget
    }

    /// The decoded frame if it is already cached.
    public func cached(_ path: String) -> CGImage? { cache.object(forKey: path as NSString) }

    /// Decoded frame for `path`: from cache, or fetched and decoded. Nil on failure or cancellation.
    public func load(_ path: String) async -> CGImage? {
        if let hit = cached(path) { return hit }
        // The fetch is shared between callers; stop it with `cancel(_:)`, not by cancelling one caller.
        return await entry(for: path).task.value
    }

    /// Start fetching in the background; results land in the cache.
    public func prefetch(_ paths: [String]) {
        for p in paths where cached(p) == nil { _ = entry(for: p) }
    }

    /// Cancel queued and running fetches for these paths (e.g. frames behind the playhead after a seek).
    public func cancel(_ paths: [String]) {
        lock.lock()
        let victims = paths.compactMap { inflight.removeValue(forKey: $0) }
        lock.unlock()
        victims.forEach { $0.task.cancel() }
    }

    public func cancelAll() {
        lock.lock()
        let victims = Array(inflight.values)
        inflight.removeAll()
        lock.unlock()
        victims.forEach { $0.task.cancel() }
    }

    /// Drop everything: cancel fetches and empty the cache (memory warning, project switch).
    public func clear() {
        cancelAll()
        cache.removeAllObjects()
    }

    public var inflightCount: Int { lock.lock(); defer { lock.unlock() }; return inflight.count }

    // MARK: internals

    private func entry(for path: String) -> Entry {
        lock.lock()
        if let e = inflight[path] { lock.unlock(); return e }
        let token = UUID()
        let task = Task.detached(priority: .userInitiated) { [self] () -> CGImage? in
            let image = await fetch(path)
            finish(path, token: token)
            return image
        }
        let e = Entry(task, token: token)
        inflight[path] = e
        lock.unlock()
        return e
    }

    /// Remove the entry unless a newer fetch for the same path replaced it after a cancel.
    private func finish(_ path: String, token: UUID) {
        lock.lock()
        if inflight[path]?.token == token { inflight[path] = nil }
        lock.unlock()
    }

    private func fetch(_ path: String) async -> CGImage? {
        do { try await limiter.acquire() } catch { return nil }
        defer { Task { await limiter.release() } }
        if Task.isCancelled { return nil }
        guard let data = try? await client.fetchData(path), !Task.isCancelled,
              let image = Self.decode(data, maxPixelSize: maxPixelSize) else { return nil }
        cache.setObject(image, forKey: path as NSString, cost: image.bytesPerRow * image.height)
        return image
    }

    /// Fully decode now (not lazily at first draw, which would stall playback on the main thread).
    static func decode(_ data: Data, maxPixelSize: Int?) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        if let maxPixelSize {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            ]
            return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
        }
        return CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}

/// Counting semaphore whose waiters leave the queue when their task is cancelled.
actor Limiter {
    private var available: Int
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    init(_ limit: Int) { available = max(limit, 1) }

    func acquire() async throws {
        if available > 0 { available -= 1; return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                if Task.isCancelled { c.resume(throwing: CancellationError()) } else { waiters.append((id, c)) }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    func release() {
        if waiters.isEmpty { available += 1 } else { waiters.removeFirst().continuation.resume() }
    }

    private func cancelWaiter(_ id: UUID) {
        if let i = waiters.firstIndex(where: { $0.id == id }) {
            waiters.remove(at: i).continuation.resume(throwing: CancellationError())
        }
    }
}
