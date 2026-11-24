import SwiftUI

/// Saved backends with live health, plus add / edit / remove. Re-checks every 15 s while visible.
struct BackendsView: View {
    @Environment(BackendStore.self) private var store
    @Environment(SessionModel.self) private var session
    @State private var editing: BackendProfile?
    @State private var adding = false
    @State private var removing: BackendProfile?

    var body: some View {
        ScreenScaffold(showsHeader: false) {
            Card("Saved backends") {
                ForEach(store.profiles) { profile in
                    BackendRow(profile: profile, status: store.status(for: profile.id),
                               isActive: profile.id == store.selectedID, hasKey: store.hasKey(for: profile.id),
                               onSelect: { select(profile) }, onEdit: { editing = profile })
                        .contextMenu {
                            Button("Edit", systemImage: "pencil") { editing = profile }
                            Button("Remove", systemImage: "trash", role: .destructive) { removing = profile }
                        }
                    if profile.id != store.profiles.last?.id { Divider() }
                }
            }
            Card("Add backend") {
                Button("Add custom backend", systemImage: "plus") { adding = true }
                    .buttonStyle(.bordered).controlSize(.large).frame(maxWidth: .infinity)
                if !missingPresets.isEmpty {
                    Menu("Restore a preset") {
                        ForEach(missingPresets, id: \.kind) { preset in
                            Button(preset.name) { store.add(preset) }
                        }
                    }
                }
                Text("Kaggle and Colab kernels stop after about 90 minutes. A restarted kernel starts with no projects.")
                    .font(.caption).foregroundStyle(.vsMuted)
                if let note = store.keyStorageNote {
                    Label(note, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.vsWarn)
                }
            }
            Card("Key storage") {
                Toggle("Allow plain-text key storage", isOn: Binding(get: { store.allowPlaintextKeys },
                                                                    set: { store.setAllowPlaintextKeys($0) }))
                Text("Access keys normally live in the Keychain. If the Keychain refuses them (some sideload setups), a key is kept in memory for the session only. Turning this on writes refused keys to the app's state file in plain text, readable by anything that can read the app's files. Leave it off unless you need keys to survive restarts.")
                    .font(.caption).foregroundStyle(.vsMuted)
            }
        }
        .navigationTitle("Backends")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            while !Task.isCancelled {
                await store.probeAll()
                try? await Task.sleep(for: .seconds(15))
            }
        }
        .sheet(item: $editing) { profile in BackendEditor(profile: profile) }
        .sheet(isPresented: $adding) { BackendEditor(profile: nil) }
        .confirmationDialog("Remove this backend and its saved access key?", isPresented: removingBinding,
                            titleVisibility: .visible, presenting: removing) { profile in
            Button("Remove \(profile.name)", role: .destructive) { remove(profile) }
        }
    }

    private var removingBinding: Binding<Bool> {
        Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
    }

    private var missingPresets: [BackendProfile] {
        BackendProfile.presets().filter { preset in !store.profiles.contains { $0.kind == preset.kind } }
    }

    private func select(_ profile: BackendProfile) {
        store.selectedID = profile.id
        Task { await session.connect(to: profile) }
    }

    private func remove(_ profile: BackendProfile) {
        let wasSelected = profile.id == store.selectedID
        store.remove(profile.id)
        if wasSelected { Task { await session.connect() } }
    }
}
