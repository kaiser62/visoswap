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
