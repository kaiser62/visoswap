import SwiftUI
import VisoSwapCore

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @State private var tab: Tab = .studio
    @State private var confirmDelete: Project?

    enum Tab: String, CaseIterable, Identifiable {
        case studio = "Studio", faces = "Faces", takes = "Takes", queue = "Queue", settings = "Server"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .studio: "play.rectangle"
            case .faces: "face.smiling"
            case .takes: "film.stack"
            case .queue: "chart.bar.doc.horizontal"
            case .settings: "network"
            }
        }
    }

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                List(selection: $model.selectedProjectID) {
                    Section("Projects") {
                        ForEach(model.projects) { p in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name).lineLimit(1)
                                if let d = p.duration { Text(formatTime(d)).font(.caption).foregroundStyle(.secondary) }
                            }
                            .tag(p.id)
                            .contextMenu { Button("Delete…", role: .destructive) { confirmDelete = p } }
                        }
                    }
                }
                Divider()
                HStack {
                    Button { Task { await model.createProject() } } label: { Label("New", systemImage: "plus") }
                    Spacer()
                    Circle().fill(color).frame(width: 8, height: 8)
                    Text(model.connected == true ? "Connected" : model.connected == false ? "Offline" : "…")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(8)
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 220)
        } detail: {
            VStack(spacing: 0) {
                Picker("", selection: $tab) {
                    ForEach(Tab.allCases) { Label($0.rawValue, systemImage: $0.icon).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().padding(8)
                if let n = model.notice {
                    HStack {
                        Text(n).font(.callout).lineLimit(2)
                        Spacer()
                        Button("Dismiss") { model.notice = nil }.buttonStyle(.borderless)
                    }
                    .padding(8).background(Color.orange.opacity(0.2))
                }
                Divider()
                switch tab {
                case .studio: StudioView()
                case .faces: FacesView(onSelected: { tab = .studio })
                case .takes: TakesView()
                case .queue: QueueView()
                case .settings: SettingsView()
                }
            }
        }
        .alert("Delete project?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Delete", role: .destructive) { if let p = confirmDelete { Task { await model.deleteProject(p.id) } } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("\(confirmDelete?.name ?? "") and its cached frames and source video will be removed.") }
    }

    private var color: Color { model.connected == true ? .green : model.connected == false ? .red : .gray }
}

func formatTime(_ s: Double) -> String {
    guard s.isFinite, s >= 0 else { return "00:00" }
    return String(format: "%02d:%02d", Int(s) / 60, Int(s) % 60)
}
