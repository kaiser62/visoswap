import SwiftUI
import VisoSwapCore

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
