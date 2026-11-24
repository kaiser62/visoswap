import SwiftUI

/// Queue tab (screen 3, Generating): upload progress, frame counts, throughput, buffer, stop controls.
struct QueueView: View {
    @Environment(SessionModel.self) private var session
    @Environment(TransferModel.self) private var transfers

    var body: some View {
        ScreenScaffold {
            if !transfers.items.isEmpty { transferCard }
            if let studio = session.studio {
                queueCard(studio)
                metricsCard(studio)
            } else {
                Card("Generation Queue") {
                    Text("Open a project in Studio to see its queue.").font(.footnote).foregroundStyle(.vsMuted)
                }
            }
        }
    }

    private var transferCard: some View {
        Card("Transfers") {
            ForEach(transfers.items.suffix(5)) { item in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("\(item.kind.rawValue) \(item.title)").font(.footnote).lineLimit(1)
                        Spacer()
                        Text(label(item.state)).font(.caption).foregroundStyle(color(item.state))
                    }
                    if item.isRunning {
                        if let f = item.fraction { ProgressView(value: f) } else { ProgressView() }
                    }
                }
            }
            if transfers.items.contains(where: { !$0.isRunning }) {
                Button("Clear finished") { transfers.clearFinished() }.font(.caption)
            }
        }
    }

    private func queueCard(_ studio: StudioModel) -> some View {
        let c = studio.counts
        return Card("Generation Queue") {
            stat("Completed", c.completed, .vsGood)
            stat("Pending", c.pending, .vsText)
            stat("Processing", c.processing, .vsActive)
            stat("Failed", c.failed, .vsBad)
            ProgressView(value: studio.coverage)
                .accessibilityLabel("Completed share")
                .accessibilityValue(studio.coverage.formatted(.percent.precision(.fractionLength(0))))
            HStack(spacing: 8) {
                if studio.running {
                    Button("Stop", role: .destructive) { Task { await studio.stopRun() } }
                    Button("Force stop", role: .destructive) { Task { await studio.stopRun(force: true) } }
                }
                if c.failed > 0 {
                    Button("Retry failed") { Task { await studio.retryFailed() } }
                }
            }
            .buttonStyle(.bordered)
        }
    }

    private func metricsCard(_ studio: StudioModel) -> some View {
        Card("Performance Metrics") {
            row("Throughput", studio.throughput.map { "\($0.formatted(.number.precision(.fractionLength(1)))) fps" } ?? "-")
            row("Avg per frame", studio.status?.averageDuration.map { "\($0.formatted(.number.precision(.fractionLength(2)))) s" } ?? "-")
            row("Overlay coverage", studio.coverage.formatted(.percent.precision(.fractionLength(0))))
            row("Buffer ahead", "\(studio.bufferAhead.formatted(.number.precision(.fractionLength(1)))) s of \(studio.bufferTarget.formatted(.number.precision(.fractionLength(0)))) s")
            row("Live updates", socketText(studio))
        }
    }

    private func socketText(_ studio: StudioModel) -> String {
        switch studio.socketState {
        case .connected: "Connected"
        case .connecting: "Connecting"
        case .disconnected: "Polling"
        case .rejected(let status): "Refused (\(status))"
        }
    }

    private func stat(_ name: String, _ value: Int, _ tint: Color) -> some View {
        HStack { Text(name); Spacer(); Text(value, format: .number).fontWeight(.bold).foregroundStyle(tint) }.font(.footnote)
    }

    private func row(_ name: String, _ value: String) -> some View {
        HStack { Text(name); Spacer(); Text(value).fontWeight(.semibold) }.font(.footnote)
    }

    private func label(_ s: TransferItem.State) -> String {
        switch s {
        case .running: "Running"
        case .done: "Done"
        case .failed(let m): m
        case .cancelled: "Cancelled"
        }
    }

    private func color(_ s: TransferItem.State) -> Color {
        switch s {
        case .running: .vsActive
        case .done: .vsGood
        case .failed: .vsBad
        case .cancelled: .vsMuted
        }
    }
}
