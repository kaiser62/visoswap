import SwiftUI

@main
struct VisoSwapApp: App {
    @State private var env = AppEnvironment()

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environment(env.store)
                .environment(env.session)
                .environment(env.transfers)
                .environment(env.router)
                .environment(env.launcher)
        }
    }
}
