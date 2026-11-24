import SwiftUI

struct BackendRow: View {
    let profile: BackendProfile
    let status: BackendStatus
    let isActive: Bool
    let hasKey: Bool
    let onSelect: () -> Void
    let onEdit: () -> Void

    private var statusColor: Color {
        switch status {
        case .online: .vsGood
        case .keyRequired, .wrongKey, .failed: .vsWarn
        case .offline: .vsBad
        default: .vsMuted
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button(action: onSelect) {
                HStack(alignment: .top, spacing: 10) {
                    StatusDot(status: status).padding(.top, 5)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(profile.name).font(.subheadline.weight(.bold))
                            if isActive { Text("Active").font(.caption).foregroundStyle(Color.accentColor) }
                        }
                        Text(profile.urlString).font(.caption).foregroundStyle(.vsMuted)
                        Text(status.label).font(.caption).foregroundStyle(statusColor)
                        if hasKey { Label("Access key saved", systemImage: "key.fill").font(.caption2).foregroundStyle(.vsMuted) }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isActive ? .isSelected : [])
            Button("Edit \(profile.name)", systemImage: "pencil", action: onEdit)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
        }
    }
}
