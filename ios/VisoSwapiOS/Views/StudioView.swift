import SwiftUI

/// Studio tab: the New Project form while a project has no video, otherwise the player, run controls and the generation queue.
struct StudioView: View {
    @Environment(SessionModel.self) private var session
    @Environment(AppRouter.self) private var router

    private var showsNewProject: Bool {
        router.creatingNew || session.selectedProject == nil || session.selectedProject?.hasVideo != true
    }

    var body: some View {
        ScreenScaffold {
            if showsNewProject {
                NewProjectView()
            } else if let studio = session.studio, studio.projectID == session.selectedProjectID {
                PlayerCard(studio: studio)
                RunModeCard(studio: studio)
                ActiveFaceCard(studio: studio)
                QueueCards(studio: studio)
            } else {
                ProgressView("Opening project...").frame(maxWidth: .infinity).padding(.top, 40)
            }
        }
    }
}

#Preview {
    let env = AppEnvironment()
    StudioView()
        .environment(env.store).environment(env.session).environment(env.transfers).environment(env.router)
}
