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

extension APIError {
    /// Classify a non-2xx answer to a download. Core's classifier is internal, so mirror the cases that matter.
    static func http(status: Int, data: Data, headers: [AnyHashable: Any]) -> APIError {
        let viaCloudflare = headers.keys.contains { "\($0)".lowercased() == "cf-ray" }
        let isJSON = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) != nil
        switch status {
        case 401: return APIError(status: status, message: "Wrong or missing access key", kind: .unauthorized)
        case 524: return APIError(status: status, message: "The tunnel timed out", kind: .timeout)
        case 530: return APIError(status: status, message: "Backend offline (HTTP 530)", kind: .offline(cloudflare: true))
        case 500...: if viaCloudflare && !isJSON { return APIError(status: status, message: "Backend offline (HTTP \(status))", kind: .offline(cloudflare: true)) }
        default: break
        }
        return APIError(status: status, message: HTTPURLResponse.localizedString(forStatusCode: status))
    }
}
