import Foundation

/// What `state.json` holds: backend profiles, selection, the last project per backend, and, only when
/// the Keychain refused a write, the keys that fell back to the file (docs/ios-app-plan.md 5.5).
struct PersistedState: Codable, Equatable, Sendable {
    var profiles: [BackendProfile] = BackendProfile.presets()
    var selectedID: UUID?
    var lastProject: [String: String] = [:]
    var fileKeys: [String: String] = [:]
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
