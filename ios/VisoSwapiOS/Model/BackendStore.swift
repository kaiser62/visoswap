import Foundation
import Observation
import VisoSwapCore

/// Saved backends, the selected one, their health, and their access keys.
///
/// Keys go to the Keychain. If the Keychain refuses (spike S6: unverified under LiveContainer) the key
/// falls back to `state.json` and `keyStorageNote` says so, as the plan requires.
@MainActor @Observable
final class BackendStore {
    private(set) var profiles: [BackendProfile]
    private(set) var statuses: [UUID: BackendStatus] = [:]
    private(set) var keyStorageNote: String?
    var selectedID: UUID? {
        didSet { if oldValue != selectedID { persist() } }
    }

    @ObservationIgnored private var state: PersistedState
    @ObservationIgnored private let keyStore: any KeyStoring
    @ObservationIgnored private let persistence: any StatePersisting
    @ObservationIgnored let clientFactory: ClientFactory
    @ObservationIgnored private var probeTasks: [UUID: Task<Void, Never>] = [:]

    init(keyStore: any KeyStoring, persistence: any StatePersisting, clientFactory: @escaping ClientFactory) {
        self.keyStore = keyStore
        self.persistence = persistence
        self.clientFactory = clientFactory
        var loaded = persistence.load() ?? PersistedState()
        if loaded.profiles.isEmpty { loaded.profiles = BackendProfile.presets() }
        state = loaded
        profiles = loaded.profiles
        selectedID = loaded.selectedID.flatMap { id in loaded.profiles.contains { $0.id == id } ? id : nil }
            ?? loaded.profiles.first?.id
        if !loaded.fileKeys.isEmpty {
            keyStorageNote = "Some access keys are stored in the app's state file because the Keychain refused them."
        }
        for key in loaded.fileKeys.values { AppLog.shared.addSecret(key) }
    }

    var selected: BackendProfile? { profiles.first { $0.id == selectedID } }

    func profile(_ id: UUID) -> BackendProfile? { profiles.first { $0.id == id } }

    // MARK: keys

    func key(for id: UUID) -> String? {
        keyStore.key(for: id) ?? state.fileKeys[id.uuidString]
    }

    func hasKey(for id: UUID) -> Bool { !(key(for: id) ?? "").isEmpty }

    /// Save or clear the key for a backend. Returns true when it went to the Keychain (or was cleared).
    @discardableResult
    func setKey(_ rawKey: String, for id: UUID) -> Bool {
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        state.fileKeys[id.uuidString] = nil
        if key.isEmpty {
            keyStore.removeKey(for: id)
            refreshKeyNote()
            persist()
            return true
        }
        AppLog.shared.addSecret(key)
        do {
            try keyStore.setKey(key, for: id)
            refreshKeyNote()
            persist()
            return true
        } catch {
            AppLog.shared.log("Keychain refused the access key (\(error.localizedDescription)); storing it in state.json", level: .warning)
            state.fileKeys[id.uuidString] = key
            refreshKeyNote()
            persist()
            return false
        }
    }

    private func refreshKeyNote() {
        keyStorageNote = state.fileKeys.isEmpty ? nil
            : "Some access keys are stored in the app's state file because the Keychain refused them."
    }

    // MARK: profiles

    func add(_ profile: BackendProfile, key: String = "") {
        profiles.append(profile)
        if !key.isEmpty { setKey(key, for: profile.id) }
        if selectedID == nil { selectedID = profile.id }
        persist()
    }

    func update(_ profile: BackendProfile) {
        guard let i = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        profiles[i] = profile
        persist()
    }

    func remove(_ id: UUID) {
        profiles.removeAll { $0.id == id }
        statuses[id] = nil
        keyStore.removeKey(for: id)
        state.fileKeys[id.uuidString] = nil
        state.lastProject[id.uuidString] = nil
        refreshKeyNote()
        if selectedID == id { selectedID = profiles.first?.id }
        persist()
    }

    func lastProject(for id: UUID) -> String? { state.lastProject[id.uuidString] }

    func setLastProject(_ projectID: String?, for id: UUID) {
        state.lastProject[id.uuidString] = projectID
        persist()
    }

    private func persist() {
        state.profiles = profiles
        state.selectedID = selectedID
        persistence.save(state)
    }

    // MARK: clients and health

    func clients(for profile: BackendProfile) -> BackendClients? {
        guard let url = profile.url else { return nil }
        return clientFactory(url, key(for: profile.id))
    }

    func status(for id: UUID) -> BackendStatus { statuses[id] ?? .unknown }

    /// Check one backend now. Overlapping checks of the same backend collapse into the newest.
    func probe(_ id: UUID) async {
        guard let profile = profile(id) else { return }
        guard let clients = clients(for: profile) else {
            statuses[id] = .failed("Invalid URL")
            return
        }
        probeTasks[id]?.cancel()
        statuses[id] = .checking
        let task = Task { [api = clients.api] in
            let result = await BackendProbe.probe(client: api)
            guard !Task.isCancelled else { return }
            self.statuses[id] = result
            AppLog.shared.log("Health \(profile.name): \(result.label)")
        }
        probeTasks[id] = task
        await task.value
    }

    func probeAll() async {
        let ids = profiles.map(\.id)
        await withTaskGroup(of: Void.self) { group in
            for id in ids { group.addTask { await self.probe(id) } }
        }
    }
}
