import Foundation

/// Upload quality choices of the New Project screen (docs/ios-app-plan.md 5.3).
enum UploadQuality: String, CaseIterable, Codable, Identifiable, Sendable {
    case original
    case p720
    case p480

    var id: String { rawValue }

    var title: String {
        switch self {
        case .original: "Original"
        case .p720: "720p"
        case .p480: "480p"
        }
    }

    /// Short edge of the transcoded video; nil for the untouched original.
    var shortEdge: Int? {
        switch self {
        case .original: nil
        case .p720: 720
        case .p480: 480
        }
    }

    /// Fixed video bitrate so the size estimate is deterministic.
    var videoBitrate: Int? {
        switch self {
        case .original: nil
        case .p720: 4_000_000
        case .p480: 1_800_000
        }
    }

    static let audioBitrate = 128_000
}
