import SwiftUI
import VisoSwapCore

/// Dashboard address and token. The token goes to the Keychain only.
struct LauncherSettingsSheet: View {
    @Environment(LauncherModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var address = ""
    @State private var token = ""
    @State private var showToken = false
    @State private var addressProblem: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("http://192.168.1.140:8765", text: $address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if let addressProblem { Text(addressProblem).font(.caption).foregroundStyle(.vsBad) }
                } header: {
                    Text("Dashboard address")
                } footer: {
                    Text("The home server running the launcher dashboard. Plain http is only accepted for addresses on your own network.")
                }
                Section {
                    HStack {
                        Group {
                            if showToken { TextField("Token", text: $token) } else { SecureField("Token", text: $token) }
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.password)
                        Button(showToken ? "Hide" : "Show") { showToken.toggle() }.buttonStyle(.borderless)
                    }
                } header: {
                    Text("Dashboard token")
                } footer: {
                    Text(model.hasToken && token.isEmpty
                         ? "A token is saved in the Keychain. Type a new one to replace it, or remove it."
                         : "Stored in the Keychain on this phone. It is never written to a file or the log.")
                }
                if model.hasToken {
                    Section { Button("Remove saved token", role: .destructive) { model.saveToken(""); token = "" } }
                }
                if let note = model.tokenStorageNote {
                    Section { Label(note, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.vsWarn) }
                }
            }
            .navigationTitle("Dashboard settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save) }
            }
            .onAppear { address = model.endpointText }
            .onChange(of: address) { addressProblem = nil }
        }
    }

    private func save() {
        if let p = model.saveEndpoint(address) { addressProblem = p.errorDescription; return }
        if !token.isEmpty || !model.hasToken { model.saveToken(token) }
        token = ""
        dismiss()
        Task { await model.refresh(force: true) }
    }
}

/// Start or restart with the dashboard's fixed option lists.
struct LauncherOptionsSheet: View {
    @Environment(LauncherModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let request: LauncherView.OptionsRequest
    @State private var gpu = "L4"
    @State private var concurrency = "auto"
    @State private var profile = false
    @State private var apiKey = "keep"

    var body: some View {
        NavigationStack {
            Form {
                if request.target == "colab" {
                    Picker("GPU", selection: $gpu) { ForEach(DashboardStartOptions.gpus, id: \.self) { Text($0) } }
                }
                Picker("Workers", selection: $concurrency) {
                    ForEach(DashboardStartOptions.concurrencies, id: \.self) { Text($0 == "auto" ? "Auto" : $0) }
                }
                Toggle("Profiling", isOn: $profile)
                Picker("Access key", selection: $apiKey) {
                    Text("Keep current").tag("keep")
                    Text("On").tag("on")
                    Text("Off").tag("off")
                }
                Section {
                    Text(request.restart
                         ? "Restart stops the running backend and starts a fresh one. This uses real GPU time."
                         : "Starting uses real GPU time on \(LauncherView.name(request.target)).")
                        .font(.footnote).foregroundStyle(.vsMuted)
                }
            }
            .navigationTitle(request.restart ? "Restart \(LauncherView.name(request.target))" : "Start \(LauncherView.name(request.target))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(request.restart ? "Restart" : "Start") {
                        let o = DashboardStartOptions(gpu: gpu, concurrency: concurrency, profile: profile, apiKey: apiKey)
                        dismiss()
                        Task { request.restart ? await model.restart(request.target, options: o) : await model.start(request.target, options: o) }
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Paste the sign-in code (Colab) or token (Kaggle) the login job is waiting for.
struct LauncherLoginSheet: View {
    @Environment(LauncherModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    let target: String
    @State private var value = ""

    private var job: LauncherJob? { model.jobs[target] }

    var body: some View {
        NavigationStack {
            Form {
                if let prompt = job?.prompt {
                    Section {
                        Text(prompt.msg).font(.footnote)
                        if let s = prompt.url, let url = URL(string: s), url.scheme == "https", url.host() == "accounts.google.com" {
                            Button("Open Google sign-in", systemImage: "safari") { openURL(url) }
                        }
                    }
                    Section("Paste here") {
                        Group {
                            if prompt.kind == "code" { TextField("Code", text: $value) } else { SecureField("Token", text: $value) }
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        Button("Send") {
                            let v = value
                            value = ""
                            Task { await model.answer(target, value: v) }
                        }
                        .disabled(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } else if let job, job.isFinished {
                    Section {
                        Label(job.ok == true ? "Login finished." : (job.error ?? "Login did not finish."),
                              systemImage: job.ok == true ? "checkmark.circle.fill" : "xmark.circle.fill")
                    }
                } else {
                    Section { HStack { ProgressView(); Text("Waiting for the dashboard...").font(.footnote) } }
                }
                if let e = model.actionErrors[target] { Section { Text(e).font(.footnote).foregroundStyle(.vsBad) } }
            }
            .navigationTitle("\(LauncherView.name(target)) login")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(job?.isFinished == false ? "Cancel login" : "Close") {
                        if job?.isFinished == false { Task { await model.cancel(target) } }
                        dismiss()
                    }
                }
            }
            .onChange(of: job?.isFinished) { _, finished in if finished == true && job?.ok == true { dismiss() } }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Log tail from the dashboard: its own action log, or the backend's remote log.
struct LauncherLogSheet: View {
    @Environment(LauncherModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let target: String
    @State private var source = "job"

    private var sources: [String] { target == "colab" ? ["job", "uvicorn", "tunnel"] : ["job", "kernel"] }

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                Picker("Source", selection: $source) {
                    ForEach(sources, id: \.self) { Text($0 == "job" ? "Actions" : $0.capitalized).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                if let e = model.logError { Text(e).font(.footnote).foregroundStyle(.vsBad).padding(.horizontal) }
                ScrollView {
                    Text(model.log?.lines.joined(separator: "\n") ?? "Loading...")
                        .font(.caption2.monospaced())
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .textSelection(.enabled)
                }
            }
            .navigationTitle("\(LauncherView.name(target)) log")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.loadLog(target: target, source: source) } }
                }
            }
            .task(id: source) { await model.loadLog(target: target, source: source) }
        }
    }
}
