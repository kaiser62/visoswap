import SwiftUI

/// Sticky header of mockup A: project switcher on the left, run state pill on the right.
struct SessionHeader: View {
    @Environment(SessionModel.self) private var session
    @Environment(AppRouter.self) private var router
    var title: String?
    var subtitle: String?

    private var resolvedTitle: String {
        title ?? session.selectedProject?.name ?? (session.backend == nil ? "No backend" : "New project")
    }

    private var resolvedSubtitle: String {
        subtitle ?? "Tap to switch project (\(session.projects.count))"
    }

    private var pill: (text: String, live: Bool) {
        if let b = session.banner, b.isConnectionLevel { return ("Offline", false) }
        if let s = session.studio, s.running { return ("Live (\(s.counts.completed))", true) }
        return ("Idle", false)
    }

    var body: some View {
        HStack {
            Button { router.showProjects = true } label: {
                VStack(alignment: .leading, spacing: 0) {
                    Text(resolvedTitle).font(.caption.weight(.bold)).lineLimit(1)
                    Text(resolvedSubtitle).font(.caption2).foregroundStyle(.vsMuted).lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .frame(maxWidth: 220, alignment: .leading)
                .background(.vsRaised, in: .rect(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).stroke(.vsLine) }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Project: \(resolvedTitle)")
            .accessibilityHint("Opens the project list")
            Spacer()
            StatusPill(title: pill.text, isLive: pill.live)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.vsCard)
        .overlay(alignment: .bottom) { Rectangle().fill(.vsLine).frame(height: 1) }
    }
}
