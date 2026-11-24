import SwiftUI

/// Add or edit one backend: name, URL, access key (Keychain), and a connection test.
struct BackendEditor: View {
    @Environment(BackendStore.self) private var store
    @Environment(SessionModel.self) private var session
    @Environment(\.dismiss) private var dismiss

    private let original: BackendProfile?
    @State private var name: String
    @State private var urlString: String
    @State private var key: String
    @State private var showKey = false
    @State private var testing = false
    @State private var testResult: BackendStatus?

    init(profile: BackendProfile?) {
        original = profile
        _name = State(initialValue: profile?.name ?? "")
        _urlString = State(initialValue: profile?.urlString ?? "https://")
        _key = State(initialValue: "")
    }

    private var parsedURL: URL? { BackendProfile.parse(urlString) }
    private var canSave: Bool { parsedURL != nil && !name.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section("Backend") {
                    TextField("Name", text: $name)
                    TextField("https://my-tunnel.example.com", text: $urlString)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !urlString.isEmpty && parsedURL == nil {
                        Text("Enter a full URL starting with http:// or https://").font(.caption).foregroundStyle(.vsBad)
                    }
                }
                Section {
                    HStack {
                        Group {
                            if showKey { TextField("Access key", text: $key) } else { SecureField("Access key", text: $key) }
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.password)
                        Button(showKey ? "Hide" : "Show") { showKey.toggle() }
                            .buttonStyle(.borderless)
                    }
                } header: {
                    Text("Access key (X-VisoSwap-Key)")
                } footer: {
                    Text(footer)
                }
                Section {
                    Button { Task { await test() } } label: {
                        HStack {
                            Text("Test connection")
                            if testing { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(parsedURL == nil || testing)
                    if let testResult {
                        Text(testResult.label).font(.footnote)
                            .foregroundStyle(testResult.isOnline ? .vsGood : .vsWarn)
                    }
                }
            }
            .navigationTitle(original == nil ? "Add backend" : "Edit backend")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(!canSave) }
            }
            .onAppear { if let original { key = store.key(for: original.id) ?? "" } }
        }
    }

    private var footer: String {
        if let note = store.keyStorageNote { return note }
        return "Saved in the Keychain for this backend only. Leave empty when the backend has no key."
    }

    private func test() async {
        guard let url = parsedURL else { return }
        testing = true
        defer { testing = false }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let clients = store.clientFactory(url, trimmed.isEmpty ? nil : trimmed)
        AppLog.shared.addSecret(trimmed)
        testResult = await BackendProbe.probe(client: clients.api)
    }

    private func save() {
        guard let url = parsedURL else { return }
        let cleanName = name.trimmingCharacters(in: .whitespaces)
        let urlText = url.absoluteString
        if var profile = original {
            let urlChanged = profile.urlString != urlText
            profile.name = cleanName
            profile.urlString = urlText
            store.update(profile)
            store.setKey(key, for: profile.id)
            if profile.id == store.selectedID { Task { await session.connect(to: profile) } }
            _ = urlChanged
        } else {
            let profile = BackendProfile(name: cleanName, urlString: urlText, kind: .custom,
                                         defaultQuality: BackendProfile.isLANHost(url.host()) ? .original : .p720)
            store.add(profile, key: key)
            Task { await store.probe(profile.id) }
        }
        dismiss()
    }
}
