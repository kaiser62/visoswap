import Foundation

/// Result of checking one backend, as the Backends screen shows it.
enum BackendStatus: Equatable, Sendable {
    case unknown
    case checking
    case online(info: String, latencyMs: Int)
    /// Health answered, but the backend wants a key and none is saved.
    case keyRequired(latencyMs: Int)
    /// Health answered, but an authenticated call got 401 with the saved key.
    case wrongKey(latencyMs: Int)
    /// Nothing answered. `cloudflare` means a tunnel edge replied: the kernel behind it is stopped.
    case offline(reason: String, cloudflare: Bool)
    case failed(String)

    var isOnline: Bool { if case .online = self { true } else { false } }

    var label: String {
        switch self {
        case .unknown: "Not checked"
        case .checking: "Checking..."
        case .online(let info, let ms): "Online · \(info) · \(ms) ms"
        case .keyRequired: "Reachable · access key required"
        case .wrongKey: "Reachable · wrong access key (401)"
        case .offline(let reason, _): reason
        case .failed(let message): message
        }
    }
}
