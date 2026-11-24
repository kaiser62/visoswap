import SwiftUI

/// Run controls under the player: mode picker, export marks, Start/Stop.
struct RunModeCard: View {
    let studio: StudioModel

    var body: some View {
        Card("Mode") {
            Picker("Mode", selection: modeBinding) {
                ForEach(RunMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(studio.running)
            Text(studio.mode.blurb).font(.caption).foregroundStyle(.vsMuted)

            if studio.mode == .export {
                HStack(spacing: 8) {
                    Button("Set start", systemImage: "arrow.right.to.line") { studio.rangeStart = studio.playhead }
                    Button("Set end", systemImage: "arrow.left.to.line") { studio.rangeEnd = studio.playhead }
                    if studio.rangeStart != nil || studio.rangeEnd != nil {
                        Button("Clear marks", systemImage: "xmark.circle") { studio.rangeStart = nil; studio.rangeEnd = nil }
                            .labelStyle(.iconOnly)
                    }
                }
                .buttonStyle(.bordered)
                .disabled(studio.running)
                Text(studio.rangeStart == nil && studio.rangeEnd == nil
                     ? "No marks: the full video is exported."
                     : "Marks: \(markText(studio.rangeStart)) to \(markText(studio.rangeEnd))")
                    .font(.caption).foregroundStyle(.vsMuted)
            }

            if let notice = studio.notice { Text(notice).font(.caption).foregroundStyle(.vsWarn) }

            if studio.running {
                Button("Stop", systemImage: "stop.fill", role: .destructive) { Task { await studio.stopRun() } }
                    .buttonStyle(.borderedProminent).tint(.vsBad).controlSize(.large).frame(maxWidth: .infinity)
            } else {
                Button("Start", systemImage: "play.fill") { Task { await studio.startRun() } }
                    .buttonStyle(.borderedProminent).controlSize(.large).frame(maxWidth: .infinity)
                    .disabled(studio.isStarting || studio.project?.sourceFaceId == nil)
                if studio.project?.sourceFaceId == nil {
                    Text("Pick a face in the Faces tab first.").font(.caption).foregroundStyle(.vsMuted)
                }
            }
        }
    }

    private var modeBinding: Binding<RunMode> {
        Binding(get: { studio.mode }, set: { mode in Task { await studio.selectMode(mode) } })
    }

    private func markText(_ t: Double?) -> String {
        guard let t else { return "-" }
        return Duration.seconds(t).formatted(.time(pattern: .minuteSecond))
    }
}
