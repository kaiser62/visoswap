import SwiftUI

/// Banner for offline / wrong key / project gone / timeout problems (P3.5), shown under the header.
struct BannerView: View {
    @Environment(SessionModel.self) private var session
    @Environment(AppRouter.self) private var router

    var body: some View {
        if let banner = session.banner {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: banner.symbol)
                    .foregroundStyle(tint(banner))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(banner.title).font(.footnote.weight(.bold))
                    Text(banner.message).font(.caption).foregroundStyle(.vsMuted)
                    HStack(spacing: 8) {
                        action(for: banner)
                        Button("Dismiss") { session.banner = nil }
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(tint(banner).opacity(0.12))
            .overlay(alignment: .bottom) { Rectangle().fill(tint(banner).opacity(0.5)).frame(height: 1) }
            .accessibilityElement(children: .contain)
        }
    }

    @ViewBuilder
    private func action(for banner: AppBanner) -> some View {
        switch banner.kind {
        case .wrongKey:
            Button("Fix key") { router.tab = .controls; session.banner = nil }
        case .projectGone:
            Button("New project") { router.creatingNew = true; router.tab = .studio; session.banner = nil }
        default:
            Button("Retry") { Task { session.banner = nil; await session.connect() } }
        }
    }

    private func tint(_ banner: AppBanner) -> Color {
        switch banner.kind {
        case .offline, .wrongKey: .vsBad
        case .timeout, .projectGone: .vsWarn
        case .problem: .vsWarn
        }
    }
}
