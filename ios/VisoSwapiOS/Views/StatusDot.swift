import SwiftUI

/// Health dot of a backend row; the meaning is also spoken, not only colored.
struct StatusDot: View {
    let status: BackendStatus

    private var color: Color {
        switch status {
        case .online: .vsGood
        case .keyRequired, .wrongKey, .failed: .vsWarn
        case .offline: .vsBad
        case .unknown, .checking: .vsMuted
        }
    }

    private var spoken: String {
        switch status {
        case .online: "Online"
        case .keyRequired, .wrongKey: "Needs a valid access key"
        case .failed: "Error"
        case .offline: "Offline"
        case .unknown: "Not checked"
        case .checking: "Checking"
        }
    }

    var body: some View {
        Circle().fill(color).frame(width: 10, height: 10)
            .accessibilityLabel(spoken)
    }
}
