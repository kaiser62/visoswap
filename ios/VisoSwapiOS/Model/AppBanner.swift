import Foundation
import VisoSwapCore

/// A problem the user should see at the top of the screen (P3.5). Classified from `APIError`.
struct AppBanner: Equatable, Identifiable, Sendable {
    enum Kind: Equatable, Sendable {
        case offline(cloudflare: Bool)
        case wrongKey
        case projectGone
        case timeout
        case problem
    }

    let kind: Kind
    let message: String
    var id: String { "\(kind)-\(message)" }

    var title: String {
        switch kind {
        case .offline(let cf): cf ? "Backend offline" : "Cannot reach the backend"
        case .wrongKey: "Wrong access key"
        case .projectGone: "Project is gone"
        case .timeout: "Backend is slow"
        case .problem: "Something went wrong"
        }
    }

    var symbol: String {
        switch kind {
        case .offline: "wifi.slash"
        case .wrongKey: "key.slash"
        case .projectGone: "questionmark.folder"
        case .timeout: "hourglass"
        case .problem: "exclamationmark.triangle"
        }
    }

    /// Backend problems that block everything (as opposed to one failed action).
    var isConnectionLevel: Bool {
        switch kind {
        case .offline, .wrongKey: true
        default: false
        }
    }

    /// Map a thrown error to a banner. `context` names what was being attempted.
    static func from(_ error: Error, context: String, projectScoped: Bool = false) -> AppBanner {
        let api = APIError.wrap(error)
        switch api.kind {
        case .offline(let cf):
            return AppBanner(kind: .offline(cloudflare: cf), message: cf
                ? "The tunnel answers but the kernel behind it is stopped (HTTP \(api.status)). Restart the backend and reconnect."
                : "\(context): \(api.message)")
        case .unauthorized:
            return AppBanner(kind: .wrongKey, message: "The backend rejected the access key. Fix it in Controls > Backends.")
        case .timeout:
            return AppBanner(kind: .timeout, message: "\(context): no answer in time. The operation may still have finished; the app re-reads its state.")
        default:
            if api.status == 404 && projectScoped {
                return AppBanner(kind: .projectGone, message: "The backend restarted and this project no longer exists. Create it again.")
            }
            return AppBanner(kind: .problem, message: "\(context): \(api.localizedDescription)")
        }
    }
}
