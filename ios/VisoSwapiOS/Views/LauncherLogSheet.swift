import SwiftUI
import VisoSwapCore

/// Log tail from the dashboard: its own action log, or the backend's remote log.
struct LauncherLogSheet: View {
    @Environment(LauncherModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let target: String
    @State private var source = "job"

    private var sources: [String] { target == "colab" ? ["job", "uvicorn", "tunnel"] : ["job", "kernel"] }

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                Picker("Source", selection: $source) {
                    ForEach(sources, id: \.self) { Text($0 == "job" ? "Actions" : $0.capitalized).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                if let e = model.logError { Text(e).font(.footnote).foregroundStyle(.vsBad).padding(.horizontal) }
                ScrollView {
                    Text(model.log?.lines.joined(separator: "\n") ?? "Loading...")
                        .font(.caption2.monospaced())
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .textSelection(.enabled)
                }
            }
            .navigationTitle("\(LauncherView.name(target)) log")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.loadLog(target: target, source: source) } }
                }
            }
            .task(id: source) { await model.loadLog(target: target, source: source) }
        }
    }
}
