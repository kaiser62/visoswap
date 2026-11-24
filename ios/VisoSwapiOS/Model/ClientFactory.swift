import Foundation
import VisoSwapCore

/// Builds the API clients for one backend. Injected so tests can return stubs.
///
/// Two clients per backend, each with its own `URLSession`: `api` for JSON and control calls, `frames`
/// for the high-fan-out frame GETs, so 16 parallel image fetches cannot starve status or playback posts.
struct BackendClients: Sendable {
    var api: any APIClientProtocol
    var frames: any APIClientProtocol
}

typealias ClientFactory = @Sendable (_ baseURL: URL, _ apiKey: String?) -> BackendClients

enum ClientFactories {
    /// Max simultaneous connections per host for the frame session; HTTP/1.1 LAN backends open one per request.
    static let frameConnections = 24

    static let live: ClientFactory = { baseURL, apiKey in
        let apiConfig = URLSessionConfiguration.default
        apiConfig.urlCache = nil
        apiConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
        apiConfig.waitsForConnectivity = false
        apiConfig.httpMaximumConnectionsPerHost = 6

        let frameConfig = URLSessionConfiguration.default
        frameConfig.httpMaximumConnectionsPerHost = frameConnections
        // Frames are immutable per URL, so the protocol cache policy plus a real disk cache is safe.
        frameConfig.urlCache = URLCache(memoryCapacity: 50 << 20, diskCapacity: 300 << 20, directory: nil)
        frameConfig.requestCachePolicy = .useProtocolCachePolicy

        return BackendClients(
            api: APIClient(baseURL: baseURL, apiKey: apiKey, session: URLSession(configuration: apiConfig)),
            frames: APIClient(baseURL: baseURL, apiKey: apiKey, session: URLSession(configuration: frameConfig)))
    }
}
