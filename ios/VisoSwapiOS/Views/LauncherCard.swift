import SwiftUI
import VisoSwapCore

struct LauncherCard: View {
    @Environment(LauncherModel.self) private var model
    @Environment(BackendStore.self) private var store
    @Environment(AppRouter.self) private var router

    let target: String
    @Binding var options: LauncherView.OptionsRequest?
    @Binding var confirmStop: String?
    @Binding var loginTarget: String?
    @Binding var logTarget: String?
    @State private var copied = false

    private var info: DashboardTarget? { model.snapshot?.targets[target] }
    private var job: LauncherJob? { model.jobs[target] }
    private var working: Bool { (info?.busy ?? false) || (info?.pending ?? false) || !(job?.isFinished ?? true) }
    private var name: String { LauncherView.name(target) }

    var body: some View {
        Card(LocalizedStringKey(name)) {
            HStack {
                Text(info?.stateHelp ?? (model.snapshot == nil ? "Checking..." : "Unknown")).font(.footnote)
                Spacer()
                StatusPill(title: (info?.state ?? "unknown").capitalized, isLive: info?.healthy ?? false)
            }
            if let summary = info?.summary, !summary.isEmpty { Text(summary).font(.caption).foregroundStyle(.vsMuted) }
            if let url = info?.url { urlRow(url) }
            healthRows
            QuotaRows(target: target)
            ForEach(info?.warnings ?? [], id: \.self) { w in
                Label(w, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.vsWarn)
            }
            if let e = info?.error, !e.isEmpty { Label(e, systemImage: "xmark.octagon.fill").font(.caption).foregroundStyle(.vsBad) }
            if let e = model.actionErrors[target] { Label(e, systemImage: "xmark.octagon.fill").font(.caption).foregroundStyle(.vsBad) }
            if let job { JobRows(target: target, job: job, loginTarget: $loginTarget) }
            controls
        }
        .accessibilityElement(children: .contain)
    }

    private func urlRow(_ url: String) -> some View {
        HStack {
            Button { UIPasteboard.general.string = url; copied = true } label: {
                Label(copied ? "Copied" : url, systemImage: copied ? "checkmark" : "doc.on.doc")
                    .font(.caption.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .buttonStyle(MinTargetButtonStyle())
            .accessibilityLabel("Copy address \(url)")
            .task(id: copied) { if copied { try? await Task.sleep(for: .seconds(2)); copied = false } }
            Spacer()
            if info?.healthy == true {
                Button("Use as backend") {
                    if model.useAsBackend(target, in: store) != nil { router.tab = .studio }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
        }
    }

    @ViewBuilder private var healthRows: some View {
        if let info {
            let h = info.health
            // API only is the one mode worth spelling out: "off" alone reads like a
            // fault, and it changes what the address in this card can even do.
            let webUI = h?.webui ?? info.webui
            let webUIrow = webUI == "off" ? "off (API only)" : (webUI ?? "")
            let rows: [(String, String)] = [
                ("GPU", info.gpu ?? ""),
                ("Uptime", info.uptimeS.map(Self.duration) ?? ""),
                ("Time left", info.timeLeftS.map(Self.duration) ?? ""),
                ("Workers", (h?.concurrency ?? info.concurrency).map(String.init) ?? ""),
                ("Access key", h?.auth ?? info.auth ?? ""),
                ("Web UI", webUIrow),
                ("Engine", h?.defaultBackend ?? ""),
                ("Version", h?.version ?? ""),
            ].filter { !$0.1.isEmpty }
            ForEach(rows, id: \.0) { row in
                LabeledContent(row.0) { Text(row.1).foregroundStyle(.vsText) }
                    .font(.caption).foregroundStyle(.vsMuted)
            }
        }
    }

    private var controls: some View {
        // Labels no longer fit one row at accessibility text sizes: stack them instead.
        ViewThatFits(in: .horizontal) {
            controlButtons(HStackLayout(spacing: 8))
            controlButtons(VStackLayout(alignment: .leading, spacing: 8))
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .font(.footnote.weight(.semibold))
    }

    /// Bordered button whose label carries the extra height, so the whole 44 pt is tappable.
    private func control(_ title: LocalizedStringKey, _ symbol: String, role: ButtonRole? = nil, iconOnly: Bool = false,
                         action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            Group {
                if iconOnly { Label(title, systemImage: symbol).labelStyle(.iconOnly) } else { Label(title, systemImage: symbol) }
            }
            .frame(minHeight: 31)
        }
    }

    private func controlButtons<L: Layout>(_ layout: L) -> some View {
        layout {
            control("Start", "play.fill") { options = .init(target: target, restart: false) }
                .disabled(info == nil || working || info?.state == "healthy" || info?.state == "running")
            control("Restart", "arrow.clockwise") { options = .init(target: target, restart: true) }
                .disabled(working || info == nil)
            // Colab only: hold a GPU before the backend is needed. Capacity is what fails, not setup.
            if target == "colab" {
                control("Hold GPU", "pause.circle") { Task { await model.provision(target) } }
                    .disabled(info == nil || working || info?.state != "down")
            }
            control("Stop", "stop.fill", role: .destructive) { confirmStop = target }
                .disabled(info == nil || working || info?.state == "down")
            control("Logs", "text.alignleft", iconOnly: true) { logTarget = target }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func duration(_ seconds: Int) -> String {
        Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated, maximumUnitCount: 2, zeroValueUnits: .hide))
    }
}
