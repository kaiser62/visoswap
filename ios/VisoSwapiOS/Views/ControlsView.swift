import SwiftUI

/// Controls tab: the active backend, upload quality, playback options, diagnostics.
/// Backends and Settings are not on the web /mobile page; they extend mockup A's visual language.
struct ControlsView: View {
    @Environment(SessionModel.self) private var session
    @Environment(BackendStore.self) private var store
    @Environment(AppRouter.self) private var router

    @AppStorage("startMuted") private var startMuted = true
    @AppStorage("keepAwake") private var keepAwake = true
    @AppStorage("lookaheadSeconds") private var lookahead = 4.0

    var body: some View {
        NavigationStack {
            ScreenScaffold(title: "Controls", subtitle: "Backend · Quality · Playback") {
                backendCard
                if let profile = store.selected { QualityCard(profile: profile) }
                playbackCard
                Card("Diagnostics") {
                    NavigationLink { LogViewerView() } label: {
                        Label("Log", systemImage: "doc.text.magnifyingglass").frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Text("Recent app events. Access keys are never written to the log.")
                        .font(.caption).foregroundStyle(.vsMuted)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    private var backendCard: some View {
        Card("Backend") {
            if let profile = store.selected {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(profile.name).font(.subheadline.weight(.bold))
                        Text(profile.urlString).font(.caption).foregroundStyle(.vsMuted).textSelection(.enabled)
                        Text(store.status(for: profile.id).label).font(.caption).foregroundStyle(color(for: store.status(for: profile.id)))
                    }
                    Spacer()
                    StatusDot(status: store.status(for: profile.id))
                }
            } else {
                Text("No backend selected.").font(.footnote).foregroundStyle(.vsMuted)
            }
            NavigationLink { BackendsView() } label: {
                Text("Backends and access keys").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }
        .task(id: store.selectedID) { if let id = store.selectedID { await store.probe(id) } }
    }

    private var playbackCard: some View {
        Card("Playback") {
            Toggle("Start muted", isOn: $startMuted)
            Toggle("Keep screen awake while playing", isOn: $keepAwake)
            Stepper(value: $lookahead, in: 2...8, step: 1) {
                HStack {
                    Text("Prefetch look-ahead")
                    Spacer()
                    Text("\(Int(lookahead)) s").foregroundStyle(.vsMuted).monospacedDigit()
                }
            }
            Text("Seconds of generated frames fetched ahead of the playhead, 16 requests at a time. Applies to the next project you open.")
                .font(.caption).foregroundStyle(.vsMuted)
        }
        .font(.footnote)
    }

    private func color(for status: BackendStatus) -> Color {
        switch status {
        case .online: .vsGood
        case .keyRequired, .wrongKey, .failed: .vsWarn
        case .offline: .vsBad
        default: .vsMuted
        }
    }
}
