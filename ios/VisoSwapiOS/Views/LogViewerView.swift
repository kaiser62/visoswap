import SwiftUI

/// In-app log (P3.5): recent events, refresh, clear, and share the log file. There is no debugger
/// on a LiveContainer install, so this is how problems get reported.
struct LogViewerView: View {
    @State private var entries: [AppLog.Entry] = []

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                if entries.isEmpty { Text("The log is empty.").foregroundStyle(.vsMuted) }
                ForEach(entries.reversed()) { entry in
                    Text(entry.line)
                        .font(.caption2.monospaced())
                        .foregroundStyle(color(entry.level))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            }
            .padding(12)
        }
        .background(.vsBackground)
        .navigationTitle("Log")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Refresh", systemImage: "arrow.clockwise") { reload() }
                if let url = AppLog.shared.exportURL, FileManager.default.fileExists(atPath: url.path) {
                    ShareLink(item: url)
                }
                Button("Clear", systemImage: "trash") { AppLog.shared.clear(); reload() }
            }
        }
        .onAppear(perform: reload)
    }

    private func reload() { entries = AppLog.shared.snapshot() }

    private func color(_ level: AppLog.Level) -> Color {
        switch level {
        case .info: .vsText
        case .warning: .vsWarn
        case .error: .vsBad
        }
    }
}
