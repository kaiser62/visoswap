import SwiftUI
import VisoSwapCore

/// Launcher tab: start, restart and stop the Kaggle and Colab backends through the home server dashboard.
struct LauncherView: View {
    @Environment(LauncherModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    @State private var showSettings = false
    @State private var options: OptionsRequest?
    @State private var confirmStop: String?
    @State private var loginTarget: String?
    @State private var logTarget: String?

    struct OptionsRequest: Identifiable {
        let target: String
        let restart: Bool
        var id: String { target + (restart ? ".restart" : ".start") }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let problem = model.problem { problemBanner(problem) }
            ScrollView {
                VStack(spacing: 12) {
                    ForEach(LauncherModel.targets, id: \.self) { target in
                        LauncherCard(target: target, options: $options, confirmStop: $confirmStop,
                                     loginTarget: $loginTarget, logTarget: $logTarget)
                    }
                    LoginsCard(loginTarget: $loginTarget)
                }
                .padding(12)
            }
            .refreshable { await model.refresh(force: true) }
        }
        .background(.vsBackground)
        // Polling lives in this task: it stops when the tab goes away or the app leaves the foreground.
        .task(id: scenePhase == .active) {
            guard scenePhase == .active, !AppEnvironment.isTesting else { return }
            await model.run()
        }
        .sheet(isPresented: $showSettings) { LauncherSettingsSheet() }
        .sheet(item: $options) { LauncherOptionsSheet(request: $0) }
        .sheet(item: $loginTarget.asIdentifiable) { LauncherLoginSheet(target: $0.value) }
        .sheet(item: $logTarget.asIdentifiable) { LauncherLogSheet(target: $0.value) }
        .confirmationDialog("Stop this backend?", isPresented: $confirmStop.isPresent, titleVisibility: .visible, presenting: confirmStop) { target in
            Button("Stop \(Self.name(target))", role: .destructive) { Task { await model.stop(target) } }
        } message: { target in
            Text("\(Self.name(target)) shuts down and any takes still on it are lost. Download them first.")
        }
    }

    static func name(_ target: String) -> String { target == "colab" ? "Colab" : "Kaggle" }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 0) {
                Text("Launcher").font(.caption.weight(.bold))
                Text(verbatim: model.endpointText).font(.caption2).foregroundStyle(.vsMuted).lineLimit(1)
            }
            Spacer()
            Button("Dashboard settings", systemImage: "gearshape") { showSettings = true }
                .labelStyle(.iconOnly)
                .buttonStyle(MinTargetButtonStyle())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .background(.vsCard)
        .overlay(alignment: .bottom) { Rectangle().fill(.vsLine).frame(height: 1) }
    }

    private func problemBanner(_ problem: LauncherProblem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: problem == .wrongToken ? "key.slash" : "wifi.exclamationmark")
                .foregroundStyle(.vsBad)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(problem.title).font(.footnote.weight(.bold))
                Text(problem.message).font(.caption).foregroundStyle(.vsMuted)
                HStack(spacing: 8) {
                    Button("Dashboard settings") { showSettings = true }
                    if case .unreachable = problem { Button("Retry") { Task { await model.refresh(force: true) } } }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(Color.vsBad.opacity(0.12))
        .overlay(alignment: .bottom) { Rectangle().fill(Color.vsBad.opacity(0.5)).frame(height: 1) }
        .accessibilityElement(children: .contain)
    }
}

// MARK: - one backend

private struct LauncherCard: View {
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
            let rows: [(String, String)] = [
                ("GPU", info.gpu ?? ""),
                ("Uptime", info.uptimeS.map(Self.duration) ?? ""),
                ("Time left", info.timeLeftS.map(Self.duration) ?? ""),
                ("Workers", (h?.concurrency ?? info.concurrency).map(String.init) ?? ""),
                ("Access key", h?.auth ?? info.auth ?? ""),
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
            .frame(minHeight: 28)
        }
    }

    private func controlButtons<L: Layout>(_ layout: L) -> some View {
        layout {
            control("Start", "play.fill") { options = .init(target: target, restart: false) }
                .disabled(info == nil || working || info?.state == "healthy" || info?.state == "running")
            control("Restart", "arrow.clockwise") { options = .init(target: target, restart: true) }
                .disabled(working || info == nil)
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

private struct QuotaRows: View {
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

private struct JobRows: View {
    @Environment(LauncherModel.self) private var model
    let target: String
    let job: LauncherJob
    @Binding var loginTarget: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if !job.isFinished { ProgressView().controlSize(.small) }
                Text(title).font(.footnote.weight(.semibold))
                Spacer()
                if job.isFinished {
                    Button("Dismiss") { model.dismissJob(target) }.font(.caption.weight(.semibold)).buttonStyle(MinTargetButtonStyle())
                } else {
                    Button("Cancel") { Task { await model.cancel(target) } }.font(.caption.weight(.semibold)).buttonStyle(MinTargetButtonStyle())
                }
            }
            .onChange(of: title) { _, new in AccessibilityNotification.Announcement("\(LauncherView.name(target)): \(new)").post() }
            if job.prompt != nil {
                Button("Enter sign-in code", systemImage: "key.horizontal") { loginTarget = target }
                    .buttonStyle(.borderedProminent).controlSize(.large)
            }
            if let e = job.error, !e.isEmpty { Text(e).font(.caption).foregroundStyle(.vsBad) }
            if !job.lines.isEmpty {
                Text(job.lines.suffix(8).joined(separator: "\n"))
                    .font(.caption2.monospaced())
                    .foregroundStyle(.vsMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(.vsRaised, in: .rect(cornerRadius: 8))
                    .textSelection(.enabled)
            }
        }
    }

    private var title: String {
        let action = job.action.capitalized
        switch job.state {
        case "done": return "\(action) finished"
        case "failed": return "\(action) failed"
        case "waiting": return "\(action) is waiting for you"
        default: return "\(action) running"
        }
    }
}

// MARK: - logins

private struct LoginsCard: View {
    @Environment(LauncherModel.self) private var model
    @Binding var loginTarget: String?

    var body: some View {
        Card("Logins") {
            if let checks = model.checks {
                ForEach(LauncherModel.targets, id: \.self) { target in
                    ForEach(checks.targets[target]?.checks ?? []) { check in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: check.isOK ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(check.isOK ? .vsGood : .vsBad)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(check.service.capitalized).font(.footnote)
                                Text(check.detail).font(.caption).foregroundStyle(.vsMuted)
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityValue(check.isOK ? "OK" : "Needs attention")
                            Spacer(minLength: 0)
                            if !check.isOK, Self.loginIDs.contains(check.id) {
                                Button("Log in") { Task { await model.login(target); loginTarget = target } }
                                    .buttonStyle(.bordered).controlSize(.large)
                            }
                        }
                        .accessibilityElement(children: .contain)
                    }
                }
            } else {
                Text("Checking logins...").font(.footnote).foregroundStyle(.vsMuted)
            }
        }
    }

    static let loginIDs: Set<String> = ["kaggle.auth", "colab.login"]
}

// MARK: - sheet helpers

extension Binding where Value == String? {
    /// A sheet item for an optional string.
    var asIdentifiable: Binding<IdentifiedString?> {
        Binding<IdentifiedString?>(get: { wrappedValue.map(IdentifiedString.init) }, set: { wrappedValue = $0?.value })
    }
}

extension Binding where Value == String? {
    /// True while the optional has a value; setting it false clears the value.
    var isPresent: Binding<Bool> {
        Binding<Bool>(get: { wrappedValue != nil }, set: { if !$0 { wrappedValue = nil } })
    }
}

struct IdentifiedString: Identifiable, Equatable {
    let value: String
    var id: String { value }
}
