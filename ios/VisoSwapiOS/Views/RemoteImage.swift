import SwiftUI
import UIKit

/// Loads an image from the backend through the API client (so the access-key header is attached).
/// Face thumbnails are immutable per URL, so decoded images are cached in memory by path.
struct RemoteImage: View {
    @Environment(SessionModel.self) private var session
    let path: String?
    var contentMode: ContentMode = .fill

    private static let cache = NSCache<NSString, UIImage>()

    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
            } else {
                Rectangle().fill(.vsRaised).overlay { Image(systemName: "person.crop.square").foregroundStyle(.vsMuted) }
            }
        }
        .task(id: path) { await load() }
    }

    private func load() async {
        guard let path, let api = session.api else { image = nil; return }
        let key = "\(api.baseURL.absoluteString)\(path)" as NSString
        if let hit = Self.cache.object(forKey: key) { image = hit; return }
        guard let data = try? await api.fetchData(path), let img = UIImage(data: data) else { return }
        Self.cache.setObject(img, forKey: key)
        image = img
    }
}
