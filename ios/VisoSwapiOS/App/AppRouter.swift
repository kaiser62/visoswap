import Observation

/// Cross-screen navigation state: the selected tab and the project switcher / New Project flags.
@MainActor @Observable
final class AppRouter {
    var tab: AppTab = .studio
    var showProjects = false
    /// Studio shows the New Project form instead of the player.
    var creatingNew = false
}
