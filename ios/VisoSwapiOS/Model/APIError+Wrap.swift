import Foundation
import VisoSwapCore

extension APIError {
    /// Normalise anything thrown by a client call into an `APIError`.
    /// Core already maps `URLError`s inside `APIClient`; stubs and other layers may throw raw errors.
    static func wrap(_ error: Error) -> APIError {
        if let api = error as? APIError { return api }
        if let url = error as? URLError {
            switch url.code {
            case .timedOut:
                return APIError(status: 0, message: "Request timed out", kind: .timeout)
            case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .notConnectedToInternet,
                 .networkConnectionLost, .secureConnectionFailed:
                return APIError(status: 0, message: url.localizedDescription, kind: .offline(cloudflare: false))
            default:
                return APIError(status: 0, message: url.localizedDescription)
            }
        }
        return APIError(status: 0, message: error.localizedDescription)
    }
}
