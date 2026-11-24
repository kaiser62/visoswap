import Foundation

/// One saved backend. The access key is not stored here (Keychain, see `KeyStoring`).
struct BackendProfile: Codable, Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        case kaggle, colab, mac, windows, custom
    }

    var id: UUID
    var name: String
    var urlString: String
    var kind: Kind
    var defaultQuality: UploadQuality
    /// Processing scale sent as `processing_scale` (1.0 = full, 0.75, 0.5).
    var processingScale: Double

    init(id: UUID = UUID(), name: String, urlString: String, kind: Kind = .custom,
         defaultQuality: UploadQuality? = nil, processingScale: Double = 1.0) {
        self.id = id
        self.name = name
        self.urlString = urlString
        self.kind = kind
        self.processingScale = processingScale
        self.defaultQuality = defaultQuality ?? (kind == .mac || kind == .windows ? .original : .p720)
    }

    /// Parsed base URL (scheme and host required; trailing slash dropped).
    var url: URL? { Self.parse(urlString) }

    static func parse(_ text: String) -> URL? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        guard let url = URL(string: s), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = url.host(), !host.isEmpty else { return nil }
        return url
    }

    /// True for hosts on the local network, where no tunnel upload cap applies.
    var isLAN: Bool { Self.isLANHost(url?.host()) }

    /// Largest upload the backend path accepts, nil when unlimited (LAN).
    var uploadCapBytes: Int64? { isLAN ? nil : UploadEstimate.tunnelCapBytes }

    static func isLANHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        if host == "localhost" || host.hasSuffix(".local") || host == "::1" { return true }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        switch (parts[0], parts[1]) {
        case (10, _), (127, _), (192, 168), (169, 254): return true
        case (172, 16...31): return true
        default: return false
        }
    }

    /// The four presets of the plan. The Mac host name is a placeholder to edit (`.local` or IP).
    static func presets() -> [BackendProfile] {
        [
            BackendProfile(name: "Kaggle (swap)", urlString: "https://swap.basic.int.eu.org", kind: .kaggle),
            BackendProfile(name: "Colab (clswap)", urlString: "https://clswap.basic.int.eu.org", kind: .colab),
            BackendProfile(name: "Mac local (LAN)", urlString: "http://studio-mac.local:8000", kind: .mac),
            BackendProfile(name: "Windows PC (LAN)", urlString: "http://192.168.1.109:8000", kind: .windows),
        ]
    }
}
