import SwiftUI
import VisoSwapCore

struct ProjectRow: View {
    let project: Project
    var isSelected = false

    private var detail: String {
        var parts: [String] = []
        if let d = project.duration, d > 0 { parts.append(Duration.seconds(d).formatted(.time(pattern: .minuteSecond))) }
        if let w = project.width, let h = project.height { parts.append("\(w)×\(h)") }
        if project.hasVideo != true { parts.append("no video") }
        if project.status == "error" { parts.append("error") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(project.name).font(.subheadline.weight(.semibold))
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.vsMuted) }
            }
            Spacer()
            if isSelected {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                    .accessibilityLabel("Open")
            }
        }
        .contentShape(.rect)
    }
}
