import SwiftUI

/// Placeholder: upload progress, generation counts, throughput, buffer ahead, stop controls.
struct QueueView: View {
    var body: some View {
        ScreenScaffold(title: "Queue", subtitle: "Generation progress") {
            Card("Generation Queue") {
                Text("Completed, pending, processing and failed frame counts.")
                    .font(.footnote).foregroundStyle(.vsMuted)
            }
            Card("Performance Metrics") {
                Text("Throughput, average per frame and buffer ahead.")
                    .font(.footnote).foregroundStyle(.vsMuted)
            }
        }
    }
}

#Preview { QueueView() }
