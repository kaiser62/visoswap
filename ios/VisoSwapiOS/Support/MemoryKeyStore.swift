import Foundation

/// In-memory key store for tests and previews. `failing` simulates a Keychain that refuses writes.
final class MemoryKeyStore: KeyStoring, @unchecked Sendable {
    struct Refused: Error {}

    private let lock = NSLock()
    private var keys: [UUID: String] = [:]
    private let failing: Bool

    init(failing: Bool = false) { self.failing = failing }

    func key(for id: UUID) -> String? { lock.withLock { keys[id] } }

    func setKey(_ key: String, for id: UUID) throws {
        if failing { throw Refused() }
        lock.withLock { keys[id] = key }
    }

    func removeKey(for id: UUID) { lock.withLock { keys[id] = nil } }
}
