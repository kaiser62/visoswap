import SwiftUI

/// Bottom bar of mockup A: Studio (with the queue), Faces, Controls, Takes, Launcher.
struct RootTabView: View {
    @Environment(SessionModel.self) private var session
    @Environment(AppRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var router = router
        TabView(selection: $router.tab) {
            Tab("Studio", systemImage: "play.rectangle", value: AppTab.studio) { StudioView() }
            Tab("Faces", systemImage: "face.smiling", value: AppTab.faces) { FacesView() }
            Tab("Controls", systemImage: "slider.horizontal.3", value: AppTab.controls) { ControlsView() }
            Tab("Takes", systemImage: "film.stack", value: AppTab.takes) { TakesView() }
            Tab("Launcher", systemImage: "bolt.horizontal", value: AppTab.launcher) { LauncherView() }
        }
        .sheet(isPresented: $router.showProjects) { ProjectsSheet() }
        .task {
            guard !AppEnvironment.isTesting else { return }
            await session.connect()
        }
        .onChange(of: scenePhase) { _, phase in
            guard !AppEnvironment.isTesting else { return }
            switch phase {
            case .background: session.studio?.suspend()
            case .active: Task { await session.studio?.activate() }
            default: break
            }
        }
    }
}
