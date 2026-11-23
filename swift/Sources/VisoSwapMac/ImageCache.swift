import AppKit
import VisoSwapCore

/// Small in-memory cache for generated frames. Frames are immutable per URL
/// (the backend serves them `immutable`), so the URL string is a safe key.
@MainActor
final class ImageCache {
    private let cache = NSCache<NSString, NSImage>()
    private var inflight = Set<String>()

    init() { cache.countLimit = 120 }

    func image(for url: String) -> NSImage? { cache.object(forKey: url as NSString) }

    func load(_ url: String, client: APIClient, completion: @escaping @MainActor (NSImage?) -> Void) {
        if let img = image(for: url) { completion(img); return }
        guard !inflight.contains(url) else { return }
        inflight.insert(url)
        Task {
            defer { inflight.remove(url) }
            guard let data = try? await client.fetchData(url), let img = NSImage(data: data) else {
                completion(nil); return
            }
            cache.setObject(img, forKey: url as NSString)
            completion(img)
        }
    }

    func prefetch(_ urls: [String], client: APIClient) {
        for u in urls where image(for: u) == nil { load(u, client: client) { _ in } }
    }

    func clear() { cache.removeAllObjects() }
}
