import SwiftUI

/// Sticky header of mockup A: project switcher on the left, run state pill on the right.
struct HeaderBar: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    let status: LocalizedStringKey
    var isLive = false

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.caption.weight(.bold))
                Text(subtitle).font(.caption2).foregroundStyle(.vsMuted)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.vsRaised, in: .rect(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).stroke(.vsLine) }
            Spacer()
            StatusPill(title: status, isLive: isLive)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.vsCard)
        .overlay(alignment: .bottom) { Rectangle().fill(.vsLine).frame(height: 1) }
    }
}
