import Foundation

/// What `state.json` holds: backend profiles, selection, the last project per backend, and, only when
/// the Keychain refused a write AND the user opted in, the keys that fell back to the file.
struct PersistedState: Codable, Equatable, Sendable {
    var profiles: [BackendProfile] = BackendProfile.presets()
    var selectedID: UUID?
    var lastProject: [String: String] = [:]
    var fileKeys: [String: String] = [:]
    /// Opt-in: when the Keychain refuses a key, write it to this file in plain text instead of keeping
    /// it in memory for the session only. Off by default.
    var allowPlaintextKeys = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        profiles = try c.decodeIfPresent([BackendProfile].self, forKey: .profiles) ?? BackendProfile.presets()
        selectedID = try c.decodeIfPresent(UUID.self, forKey: .selectedID)
        lastProject = try c.decodeIfPresent([String: String].self, forKey: .lastProject) ?? [:]
        fileKeys = try c.decodeIfPresent([String: String].self, forKey: .fileKeys) ?? [:]
        allowPlaintextKeys = try c.decodeIfPresent(Bool.self, forKey: .allowPlaintextKeys) ?? false
    }
}

protocol StatePersisting: Sendable {
    func load() -> PersistedState?
    func save(_ state: PersistedState)
}

/// `Application Support/visoswap/state.json`.
struct FileStatePersistence: StatePersisting {
    let url: URL

    init(url: URL = URL.applicationSupportDirectory.appending(path: "visoswap/state.json")) { self.url = url }

    func load() -> PersistedState? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(PersistedState.self, from: data)
    }

    func save(_ state: PersistedState) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

/// Test double that keeps the state in memory.
final class MemoryStatePersistence: StatePersisting, @unchecked Sendable {
    private let lock = NSLock()
    private var state: PersistedState?

    init(_ state: PersistedState? = nil) { self.state = state }

    func load() -> PersistedState? { lock.withLock { state } }
    func save(_ state: PersistedState) { lock.withLock { self.state = state } }
}
