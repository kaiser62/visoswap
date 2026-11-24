import SwiftUI

/// "Live (312)" / "Idle" pill from the header of mockup A.
struct StatusPill: View {
    let title: String
    var isLive = false

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Circle().frame(width: 7, height: 7)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(isLive ? Color.accentColor : .vsMuted)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(isLive ? Color.accentColor.opacity(0.12) : .vsRaised, in: .capsule)
        .overlay { Capsule().stroke(isLive ? Color.accentColor.opacity(0.4) : .vsLine) }
        .accessibilityElement(children: .combine)
    }
}
