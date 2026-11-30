import Foundation
import Observation

/// Cross-screen navigation state: the selected tab and the project switcher / New Project flags.
@MainActor @Observable
final class AppRouter {
    var tab: AppTab = .studio
    var showProjects = false
    /// Studio shows the New Project form instead of the player.
    var creatingNew = false

    init() {
        #if DEBUG
        // Test hook: open a named tab at launch, so a build can be driven without typing/tapping.
        // Debug builds only, never in a release.
        if let raw = ProcessInfo.processInfo.environment["VISOSWAP_START_TAB"]?.lowercased(),
           let t = [AppTab.studio: "studio", .faces: "faces", .controls: "controls", .takes: "takes", .launcher: "launcher"]
                        .first(where: { $0.value == raw })?.key {
            tab = t
        }
        #endif
    }
}
