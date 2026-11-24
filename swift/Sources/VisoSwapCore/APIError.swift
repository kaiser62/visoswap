import Foundation

/// Error from the backend or the transport underneath it.
///
/// `status` is the HTTP status, or 0 when no response arrived (transport failure,
/// decoding failure). `kind` is the classification the UI branches on; `message`
/// is the human-readable detail.
public struct APIError: Error, LocalizedError, Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// Backend unreachable. `cloudflare` is true when a Cloudflare edge answered
        /// with its own error page (530/1033, 502...): the tunnel is up but the kernel behind it is not.
        case offline(cloudflare: Bool)
        /// 401: missing or wrong access key.
        case unauthorized
        /// 524, or the request timed out locally. The operation may still have completed server side.
        case timeout
        /// Any other non-2xx answer.
        case http
        /// 422 with a FastAPI `detail` list; one string per problem, e.g. "body.name: field required".
        case validation([String])
        /// A 2xx answer that did not decode into the expected type.
        case decoding
    }

    public var status: Int
    public var message: String
    public var kind: Kind

    public init(status: Int, message: String, kind: Kind = .http) {
        self.status = status
        self.message = message
        self.kind = kind
    }

    public var errorDescription: String? {
        switch kind {
        case .offline(let cloudflare):
            return cloudflare ? "Backend is offline (the kernel behind the tunnel is stopped)" : "Cannot reach the backend"
        case .unauthorized: return "Wrong or missing access key"
        case .timeout: return "The backend took too long to answer"
        case .validation(let problems): return "Invalid request: " + problems.joined(separator: "; ")
        case .decoding: return "Unexpected response from the backend: \(message)"
        case .http: return "HTTP \(status): \(message)"
        }
    }

    // MARK: classification

    /// Classify a non-2xx HTTP answer.
    static func from(status: Int, data: Data, headers: [AnyHashable: Any]) -> APIError {
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let detail = obj?["detail"]
        let message = Self.message(detail: detail, status: status)
        let viaCloudflare = Self.isCloudflare(headers)

        if status == 401 { return APIError(status: status, message: message, kind: .unauthorized) }
        if status == 524 { return APIError(status: status, message: message, kind: .timeout) }
        if status == 422, let list = detail as? [[String: Any]] {
            let problems = list.map { item -> String in
                let loc = (item["loc"] as? [Any])?.map { "\($0)" }.joined(separator: ".") ?? ""
                let msg = (item["msg"] as? String) ?? "invalid"
                return loc.isEmpty ? msg : "\(loc): \(msg)"
            }
            return APIError(status: status, message: message, kind: .validation(problems))
        }
        // 530 is Cloudflare's own code (tunnel has no origin: error 1033). Other 5xx are only
        // "offline" when the body is not our FastAPI JSON error and Cloudflare produced it.
        if status == 530 || (status >= 500 && detail == nil && viaCloudflare) {
            return APIError(status: status, message: "Backend offline (HTTP \(status))", kind: .offline(cloudflare: true))
        }
        return APIError(status: status, message: message, kind: .http)
    }

    /// Wrap a transport failure.
    static func from(_ error: URLError) -> APIError {
        switch error.code {
        case .timedOut:
            return APIError(status: 0, message: "Request timed out", kind: .timeout)
        case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .notConnectedToInternet,
             .networkConnectionLost, .internationalRoamingOff, .secureConnectionFailed:
            return APIError(status: 0, message: error.localizedDescription, kind: .offline(cloudflare: false))
        default:
            return APIError(status: 0, message: error.localizedDescription, kind: .http)
        }
    }

    static func decoding(_ error: Error) -> APIError {
        APIError(status: 0, message: String(describing: error), kind: .decoding)
    }

    private static func isCloudflare(_ headers: [AnyHashable: Any]) -> Bool {
        for (k, v) in headers {
            let key = "\(k)".lowercased()
            if key == "cf-ray" { return true }
            if key == "server", "\(v)".lowercased().contains("cloudflare") { return true }
        }
        return false
    }

    private static func message(detail: Any?, status: Int) -> String {
        if let s = detail as? String { return s }
        if let o = detail as? [String: Any], let m = o["message"] as? String { return m }
        if let list = detail as? [[String: Any]], let m = list.first?["msg"] as? String { return m }
        return HTTPURLResponse.localizedString(forStatusCode: status)
    }
}
