import AppKit
import ImageIO
import VisoSwapCore

/// Small in-memory cache for generated frames. Frames are immutable per URL
/// (the backend serves them `immutable`), so the URL string is a safe key.
@MainActor
final class ImageCache {
    private let cache = NSCache<NSString, NSImage>()
    private var inflight = Set<String>()
    private let maxConcurrent = 4

    init() { cache.countLimit = 400 }

    func image(for url: String) -> NSImage? { cache.object(forKey: url as NSString) }

    func load(_ url: String, client: APIClient, completion: @escaping @MainActor (NSImage?) -> Void) {
        if let img = image(for: url) { completion(img); return }
        guard !inflight.contains(url), inflight.count < maxConcurrent else { return }
        inflight.insert(url)
        Task {
            defer { inflight.remove(url) }
            // Fetch and fully decode off the main thread: NSImage(data:) alone
            // decodes lazily at first draw, which stalls playback on main.
            let img: NSImage? = await Task.detached(priority: .userInitiated) { () -> NSImage? in
                guard let data = try? await client.fetchData(url),
                      let src = CGImageSourceCreateWithData(data as CFData, nil),
                      let cg = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
                else { return nil }
                return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }.value
            guard let img else { completion(nil); return }
            cache.setObject(img, forKey: url as NSString)
            completion(img)
        }
    }

    func prefetch(_ urls: [String], client: APIClient) {
        for u in urls where image(for: u) == nil { load(u, client: client) { _ in } }
    }

    func clear() { cache.removeAllObjects() }
}
