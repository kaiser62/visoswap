import SwiftUI

/// Thin strip under the banner while a transfer runs: progress plus the "keep VisoSwap open" notice.
struct TransferStrip: View {
    @Environment(TransferModel.self) private var transfers

    var body: some View {
        if let item = transfers.active.first {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("\(item.kind.rawValue) \(item.title)").font(.caption.weight(.semibold)).lineLimit(1)
                    Spacer()
                    if let f = item.fraction { Text(f, format: .percent.precision(.fractionLength(0))).font(.caption.monospacedDigit()) }
                }
                if let f = item.fraction {
                    ProgressView(value: f)
                } else {
                    ProgressView()
                }
                Text(transfers.wasInterrupted
                     ? "The system paused VisoSwap. Reopen it and retry the transfer."
                     : "Keep VisoSwap open until this finishes.")
                    .font(.caption2)
                    .foregroundStyle(transfers.wasInterrupted ? .vsBad : .vsMuted)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.vsCard)
            .overlay(alignment: .bottom) { Rectangle().fill(.vsLine).frame(height: 1) }
            .accessibilityElement(children: .combine)
        }
    }
}
