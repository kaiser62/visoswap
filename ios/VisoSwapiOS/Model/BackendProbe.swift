import Foundation
import VisoSwapCore

/// Classifies a backend from three signals: unauthenticated `/api/health`, then one authenticated call.
enum BackendProbe {
    /// Pure mapping, kept separate from the network so every case is testable.
    static func classify(health: Result<Health, APIErrorBox>, auth: Result<Void, APIErrorBox>?,
                         hasKey: Bool, latencyMs: Int) -> BackendStatus {
        switch health {
        case .failure(let box):
            return offlineStatus(box.error)
        case .success(let h):
            if h.authRequired && !hasKey { return .keyRequired(latencyMs: latencyMs) }
            guard let auth else { return .online(info: describe(h), latencyMs: latencyMs) }
            switch auth {
            case .success: return .online(info: describe(h), latencyMs: latencyMs)
            case .failure(let box):
                if case .unauthorized = box.error.kind {
                    return hasKey ? .wrongKey(latencyMs: latencyMs) : .keyRequired(latencyMs: latencyMs)
                }
                return offlineStatus(box.error)
            }
        }
    }

    private static func offlineStatus(_ error: APIError) -> BackendStatus {
        switch error.kind {
        case .offline(let cloudflare):
            if cloudflare { return .offline(reason: "Kernel stopped · tunnel is up, backend is not (HTTP \(error.status))", cloudflare: true) }
            return .offline(reason: "Cannot reach the backend", cloudflare: false)
        case .timeout: return .offline(reason: "No answer (timed out)", cloudflare: false)
        case .unauthorized: return .failed("Wrong access key (401)")
        default: return .failed(error.localizedDescription)
        }
    }

    private static func describe(_ h: Health) -> String {
        var parts: [String] = []
        if let b = h.defaultBackend { parts.append(b) }
        if let c = h.concurrency { parts.append("concurrency \(c)") }
        return parts.isEmpty ? "ready" : parts.joined(separator: " · ")
    }

    /// Run the checks against a client. Health is unauthenticated, so a failure there means offline;
    /// when health works, one authenticated call (`listProjects`) tells wrong key from fine.
    static func probe(client: any APIClientProtocol) async -> BackendStatus {
        let start = ContinuousClock.now
        func ms() -> Int {
            let d = ContinuousClock.now - start
            return Int(d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000)
        }
        let health: Result<Health, APIErrorBox>
        do { health = .success(try await client.healthInfo()) } catch { health = .failure(APIErrorBox(error)) }
        let latency = ms()
        guard case .success(let h) = health else {
            return classify(health: health, auth: nil, hasKey: client.apiKey != nil, latencyMs: latency)
        }
        let hasKey = client.apiKey != nil
        if h.authRequired && !hasKey {
            return classify(health: health, auth: nil, hasKey: hasKey, latencyMs: latency)
        }
        let auth: Result<Void, APIErrorBox>
        do { _ = try await client.listProjects(); auth = .success(()) } catch { auth = .failure(APIErrorBox(error)) }
        return classify(health: health, auth: auth, hasKey: hasKey, latencyMs: latency)
    }
}
