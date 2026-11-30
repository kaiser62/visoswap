import Foundation
import VisoSwapCore

/// What the Launcher needs from the dashboard. `DashboardClient` is the real one; tests use a stub.
protocol DashboardAPI: Sendable {
    func dashboard(refresh: Bool) async throws -> DashboardSnapshot
    func quotas(refresh: Bool) async throws -> QuotaSnapshot
    func checks(refresh: Bool) async throws -> ChecksSnapshot
    func logs(target: String, source: String, lines: Int) async throws -> DashboardLogTail
    func job(_ id: String, since: Int) async throws -> DashboardJob
    func start(target: String, options: DashboardStartOptions) async throws -> String
    func restart(target: String, options: DashboardStartOptions) async throws -> String
    func stop(target: String) async throws -> String
    /// Colab only: obtain and provision a GPU now (`--setup`), leaving the backend down.
    func provision(target: String) async throws -> String
    func login(target: String) async throws -> String
    func answer(job: String, value: String) async throws
    func cancel(job: String) async throws
}

extension DashboardClient: DashboardAPI {}

typealias DashboardFactory = @Sendable (_ baseURL: URL, _ token: String) -> any DashboardAPI

enum DashboardFactories {
    static let live: DashboardFactory = { baseURL, token in
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.timeoutIntervalForResource = 200
        config.httpCookieStorage = nil
        return DashboardClient(baseURL: baseURL, token: token, session: URLSession(configuration: config))
    }
}
