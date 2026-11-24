import SwiftUI
import VisoSwapCore

/// Launcher tab: start, restart and stop the Kaggle and Colab backends through the home server dashboard.
struct LauncherView: View {
    @Environment(LauncherModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    @State private var showSettings = false
    @State private var options: OptionsRequest?
    @State private var confirmStop: String?
    @State private var loginTarget: String?
    @State private var logTarget: String?

    struct OptionsRequest: Identifiable {
        let target: String
        let restart: Bool
        var id: String { target + (restart ? ".restart" : ".start") }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let problem = model.problem { problemBanner(problem) }
            ScrollView {
                VStack(spacing: 12) {
                    ForEach(LauncherModel.targets, id: \.self) { target in
                        LauncherCard(target: target, options: $options, confirmStop: $confirmStop,
                                     loginTarget: $loginTarget, logTarget: $logTarget)
                    }
                    LoginsCard(loginTarget: $loginTarget)
                }
                .padding(12)
            }
            .refreshable { await model.refresh(force: true) }
        }
        .background(.vsBackground)
        // Polling lives in this task: it stops when the tab goes away or the app leaves the foreground.
        .task(id: scenePhase == .active) {
            guard scenePhase == .active, !AppEnvironment.isTesting else { return }
            await model.run()
        }
        .sheet(isPresented: $showSettings) { LauncherSettingsSheet() }
        .sheet(item: $options) { LauncherOptionsSheet(request: $0) }
        .sheet(item: $loginTarget.asIdentifiable) { LauncherLoginSheet(target: $0.value) }
        .sheet(item: $logTarget.asIdentifiable) { LauncherLogSheet(target: $0.value) }
        .confirmationDialog("Stop this backend?", isPresented: $confirmStop.isPresent, titleVisibility: .visible, presenting: confirmStop) { target in
            Button("Stop \(Self.name(target))", role: .destructive) { Task { await model.stop(target) } }
        } message: { target in
            Text("\(Self.name(target)) shuts down and any takes still on it are lost. Download them first.")
        }
    }

    static func name(_ target: String) -> String { target == "colab" ? "Colab" : "Kaggle" }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 0) {
                Text("Launcher").font(.caption.weight(.bold))
                Text(verbatim: model.endpointText).font(.caption2).foregroundStyle(.vsMuted).lineLimit(1)
            }
            Spacer()
            Button("Dashboard settings", systemImage: "gearshape") { showSettings = true }
                .labelStyle(.iconOnly)
                .buttonStyle(MinTargetButtonStyle())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .background(.vsCard)
        .overlay(alignment: .bottom) { Rectangle().fill(.vsLine).frame(height: 1) }
    }

    private func problemBanner(_ problem: LauncherProblem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: problem == .wrongToken ? "key.slash" : "wifi.exclamationmark")
                .foregroundStyle(.vsBad)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(problem.title).font(.footnote.weight(.bold))
                Text(problem.message).font(.caption).foregroundStyle(.vsMuted)
                HStack(spacing: 8) {
                    Button("Dashboard settings") { showSettings = true }
                    if case .unreachable = problem { Button("Retry") { Task { await model.refresh(force: true) } } }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(Color.vsBad.opacity(0.12))
        .overlay(alignment: .bottom) { Rectangle().fill(Color.vsBad.opacity(0.5)).frame(height: 1) }
        .accessibilityElement(children: .contain)
    }
}
