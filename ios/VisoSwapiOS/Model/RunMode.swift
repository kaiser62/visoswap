import Foundation

/// The three run modes of the Studio screen (same words as the web /mobile page).
enum RunMode: String, CaseIterable, Identifiable, Sendable {
    case live = "Stream-Live"
    case interval = "Interval"
    case export = "Export"

    var id: String { rawValue }

    /// Value of the backend's `generation_mode`; export runs use the project's current mode.
    var backendMode: String? {
        switch self {
        case .live: "stream"
        case .interval: "interval"
        case .export: nil
        }
    }

    var blurb: String {
        switch self {
        case .live: "Generates a rolling buffer ahead of the playhead while the video plays."
        case .interval: "Generates frames at a fixed interval across the video."
        case .export: "Renders the full video, or the range between your start and end marks."
        }
    }

    init(backendMode: String?) { self = backendMode == "interval" ? .interval : .live }
}
