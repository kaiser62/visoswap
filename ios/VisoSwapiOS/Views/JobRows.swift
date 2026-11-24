import SwiftUI
import VisoSwapCore

struct JobRows: View {
    @Environment(LauncherModel.self) private var model
    let target: String
    let job: LauncherJob
    @Binding var loginTarget: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if !job.isFinished { ProgressView().controlSize(.small) }
                Text(title).font(.footnote.weight(.semibold))
                Spacer()
                if job.isFinished {
                    Button("Dismiss") { model.dismissJob(target) }.font(.caption.weight(.semibold)).buttonStyle(MinTargetButtonStyle())
                } else {
                    Button("Cancel") { Task { await model.cancel(target) } }.font(.caption.weight(.semibold)).buttonStyle(MinTargetButtonStyle())
                }
            }
            .onChange(of: title) { _, new in AccessibilityNotification.Announcement("\(LauncherView.name(target)): \(new)").post() }
            if job.prompt != nil {
                Button("Enter sign-in code", systemImage: "key.horizontal") { loginTarget = target }
                    .buttonStyle(.borderedProminent).controlSize(.large)
            }
            if let e = job.error, !e.isEmpty { Text(e).font(.caption).foregroundStyle(.vsBad) }
            if !job.lines.isEmpty {
                Text(job.lines.suffix(8).joined(separator: "\n"))
                    .font(.caption2.monospaced())
                    .foregroundStyle(.vsMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(.vsRaised, in: .rect(cornerRadius: 8))
                    .textSelection(.enabled)
            }
        }
    }

    private var title: String {
        let action = job.action.capitalized
        switch job.state {
        case "done": return "\(action) finished"
        case "failed": return "\(action) failed"
        case "waiting": return "\(action) is waiting for you"
        default: return "\(action) running"
        }
    }
}
