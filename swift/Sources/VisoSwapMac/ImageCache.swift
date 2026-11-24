import AppKit
import VisoSwapCore

/// AppKit face of `FrameFetcher` (VisoSwapCore): fetching, decoding and bounded concurrency live
/// there; this keeps the `NSImage` API the player uses. Frames are immutable per URL
/// (the backend serves them `immutable`), so the URL string is a safe key.
@MainActor
final class ImageCache {
    private var fetcher: FrameFetcher?
    private var fetcherClient: APIClient?
    private let images = NSCache<NSString, NSImage>()

    init() { images.countLimit = 400 }

    /// One fetcher per backend client; a new client (server switched) starts empty.
    private func fetcher(for client: APIClient) -> FrameFetcher {
        if let fetcher, fetcherClient === client { return fetcher }
        fetcher?.clear()
        images.removeAllObjects()
        let f = FrameFetcher(client: client)
        fetcher = f; fetcherClient = client
        return f
    }

    func image(for url: String) -> NSImage? {
        if let img = images.object(forKey: url as NSString) { return img }
        guard let cg = fetcher?.cached(url) else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        images.setObject(img, forKey: url as NSString)
        return img
    }

    func load(_ url: String, client: APIClient, completion: @escaping @MainActor (NSImage?) -> Void) {
        if let img = image(for: url) { completion(img); return }
        let f = fetcher(for: client)
        Task {
            let cg = await f.load(url)
            guard cg != nil, let img = self.image(for: url) else { completion(nil); return }
            completion(img)
        }
    }

    func prefetch(_ urls: [String], client: APIClient) {
        fetcher(for: client).prefetch(urls)
    }

    func clear() {
        fetcher?.clear()
        images.removeAllObjects()
    }
}
