import SwiftUI
import VisoSwapCore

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
