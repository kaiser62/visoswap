import SwiftUI
import VisoSwapCore

struct QuotaRows: View {
    @Environment(LauncherModel.self) private var model
    let target: String

    var body: some View {
        if let q = model.quotas?.quotas[target] {
            VStack(alignment: .leading, spacing: 2) {
                if target == "kaggle", let g = q.gpu, let rem = g.remaining, let total = g.total {
                    LabeledContent("GPU hours") { Text("\(rem.formatted(.number.precision(.fractionLength(0...1)))) of \(total.formatted(.number.precision(.fractionLength(0...1)))) left").foregroundStyle(.vsText) }
                    if let reset = Self.resetDate(g.refreshAt) {
                        LabeledContent("Resets") { Text(reset.formatted(date: .abbreviated, time: .omitted)).foregroundStyle(.vsText) }
                    }
                } else if target == "colab", let bal = q.balance {
                    LabeledContent("Compute units") { Text(bal.formatted(.number.precision(.fractionLength(0...2)))).foregroundStyle(.vsText) }
                    if let rate = q.rate { LabeledContent("Burn") { Text("\(rate.formatted(.number.precision(.fractionLength(0...2)))) per hour").foregroundStyle(.vsText) } }
                    if let h = q.hoursLeft { LabeledContent("Left at this rate") { Text("\(h.formatted(.number.precision(.fractionLength(0...1)))) h").foregroundStyle(.vsText) } }
                } else if !q.summary.isEmpty && !q.pending {
                    Text(q.summary).font(.caption).foregroundStyle(.vsMuted)
                }
                if !q.warnText.isEmpty {
                    Label(q.warnText, systemImage: "exclamationmark.triangle.fill").foregroundStyle(q.warn == "empty" ? .vsBad : .vsWarn)
                }
            }
            .font(.caption).foregroundStyle(.vsMuted)
        }
    }

    static func resetDate(_ iso: String?) -> Date? {
        guard let iso else { return nil }
        return try? Date(iso, strategy: .iso8601)
    }
}
