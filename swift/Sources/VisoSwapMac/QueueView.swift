import SwiftUI
import VisoSwapCore

struct QueueView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Compose queue").font(.headline); Spacer()
                Button { Task { await model.compose() } } label: { Label("Compose current project", systemImage: "square.stack.3d.up") }
                    .disabled(model.selectedProjectID == nil || model.running)
                Button { Task { await model.refreshJobs() } } label: { Image(systemName: "arrow.clockwise") }
            }
            if model.jobs.isEmpty {
                ContentUnavailable(title: "No compose jobs", detail: "Compose turns generated frames into a take.")
            } else {
                List(model.jobs) { j in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(j.projectName).bold(); Text(j.state).foregroundStyle(.secondary); Spacer()
                            if j.state == "pending" || j.state == "running" { Button("Cancel") { Task { await model.cancelJob(j) } } }
                            else { Button("Forget") { Task { await model.forgetJob(j) } } }
                        }
                        if j.totalFrames > 0 { ProgressView(value: Double(j.framesWritten), total: Double(j.totalFrames)) }
                        if let e = j.error { Text(e).font(.caption).foregroundStyle(.red) }
                        if let o = j.outputName { Text(o).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
        }
        .padding(12)
        .task { await model.refreshJobs() }
        .task {
            // Light polling while this tab is open: compose has no socket.
            while !Task.isCancelled { try? await Task.sleep(nanoseconds: 2_000_000_000); await model.refreshJobs() }
        }
    }
}
