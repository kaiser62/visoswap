import Foundation

/// Composition root: builds the long-lived models once. Startup does nothing on the network under
/// XCTest, so hosted unit tests never ping a backend.
@MainActor
final class AppEnvironment {
    let store: BackendStore
    let session: SessionModel
    let transfers: TransferModel
    let launcher: LauncherModel
    let router = AppRouter()

    static var isTesting: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || ProcessInfo.processInfo.environment["VISOSWAP_INERT"] != nil
    }

    init() {
        let testing = Self.isTesting
        store = BackendStore(
            keyStore: KeychainKeyStore(),
            persistence: testing ? MemoryStatePersistence() : FileStatePersistence(),
            clientFactory: ClientFactories.live)
        session = SessionModel(store: store)
        transfers = TransferModel(grace: UIKitBackgroundGrace())
        launcher = LauncherModel(keyStore: KeychainKeyStore(),
                                 defaults: testing ? (UserDefaults(suiteName: "visoswap.tests") ?? .standard) : .standard)
    }
}
