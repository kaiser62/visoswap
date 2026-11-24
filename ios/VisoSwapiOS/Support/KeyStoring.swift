import Foundation

/// Where per-backend access keys live. The Keychain implementation is the real one; tests use memory.
protocol KeyStoring: Sendable {
    func key(for id: UUID) -> String?
    func setKey(_ key: String, for id: UUID) throws
    func removeKey(for id: UUID)
}
