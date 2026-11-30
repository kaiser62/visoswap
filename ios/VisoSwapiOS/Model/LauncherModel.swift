import Foundation
import Observation
import VisoSwapCore

/// Why the dashboard cannot be used right now. Drives the banner on the Launcher tab.
enum LauncherProblem: Equatable, Sendable {
    case notConfigured
    case unreachable(String)
    case wrongToken
    case rateLimited(String)
    case other(String)

    var title: String {
        switch self {
        case .notConfigured: "No dashboard token"
        case .unreachable: "Dashboard unreachable"
        case .wrongToken: "Wrong dashboard token"
        case .rateLimited: "Too many attempts"
        case .other: "Dashboard problem"
        }
    }

    var message: String {
        switch self {
        case .notConfigured: "Add the dashboard address and token in Dashboard settings."
        case .unreachable(let d): "Cannot reach the home server dashboard. Check the phone is on the home Wi-Fi and the container is running. \(d)"
        case .wrongToken: "The dashboard rejected the token. Re-enter it in Dashboard settings."
        case .rateLimited(let d): d
        case .other(let d): d
        }
    }

    static func from(_ error: Error) -> LauncherProblem {
        let api = APIError.wrap(error)
        switch api.kind {
        case .unauthorized: return .wrongToken
        case .offline, .timeout: return .unreachable(api.message)
        case .decoding: return .other("That address answered, but it does not look like the VisoSwap dashboard.")
        default: return api.status == 429 ? .rateLimited(api.message) : .other(api.message)
        }
    }
}

/// Live state of the launcher job the phone started (or is watching) for one backend.
struct LauncherJob: Equatable, Sendable {
    var id: String
    var action: String
    var state: String
    var lines: [String] = []
    var next = 0
    var prompt: DashboardPrompt?
    var ok: Bool?
    var error: String?

    var isFinished: Bool { state == "done" || state == "failed" }
}

/// The Launcher tab's model: one dashboard on the home server that starts and stops the Kaggle and Colab backends.
@MainActor @Observable
final class LauncherModel {
    static let targets = ["kaggle", "colab"]
    static let defaultURL = "http://192.168.1.140:8765"
    /// Keychain account of the dashboard token (the same store as backend keys; never a state file).
    static let tokenAccount = UUID(uuidString: "D0D0D0D0-0000-4000-8000-00000000DA5B")!
    private static let urlDefaultsKey = "launcher.dashboardURL"

    private(set) var snapshot: DashboardSnapshot?
    private(set) var quotas: QuotaSnapshot?
    private(set) var checks: ChecksSnapshot?
    private(set) var problem: LauncherProblem?
    private(set) var jobs: [String: LauncherJob] = [:]
    private(set) var actionErrors: [String: String] = [:]
    private(set) var log: DashboardLogTail?
    private(set) var logError: String?
    private(set) var loading = false
    private(set) var endpointText: String
    private(set) var tokenStorageNote: String?

    @ObservationIgnored private let keyStore: any KeyStoring
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let factory: DashboardFactory
    @ObservationIgnored private var sessionToken: String?
    @ObservationIgnored private var lastSlowRefresh: Date?
    @ObservationIgnored private var pollPass = 0
    @ObservationIgnored private var rateLimitedUntil: Date?

    init(keyStore: any KeyStoring, defaults: UserDefaults = .standard, factory: @escaping DashboardFactory = DashboardFactories.live) {
        self.keyStore = keyStore
        self.defaults = defaults
        self.factory = factory
        endpointText = defaults.string(forKey: Self.urlDefaultsKey) ?? Self.defaultURL
        #if DEBUG
        // Test hook: point a debug build at a throwaway dashboard without typing a
        // 40-char token into a SecureField. Debug builds only, never in a release.
        let env = ProcessInfo.processInfo.environment
        if let u = env["VISOSWAP_DASHBOARD_URL"], !u.isEmpty { endpointText = u }
        if let t = env["VISOSWAP_DASHBOARD_TOKEN"], !t.isEmpty {
            try? keyStore.setKey(t, for: Self.tokenAccount)
        }
        #endif
        if let t = keyStore.key(for: Self.tokenAccount) { AppLog.shared.addSecret(t) }
    }

    // MARK: settings

    var token: String? { keyStore.key(for: Self.tokenAccount) ?? sessionToken }
    var hasToken: Bool { !(token ?? "").isEmpty }

    var endpoint: Result<URL, DashboardEndpoint.Problem> { DashboardEndpoint.parse(endpointText) }

    /// Validate and store the address. Plain http is refused off the LAN.
    @discardableResult
    func saveEndpoint(_ text: String) -> DashboardEndpoint.Problem? {
        switch DashboardEndpoint.parse(text) {
        case .failure(let p): return p
        case .success(let url):
            endpointText = url.absoluteString
            defaults.set(endpointText, forKey: Self.urlDefaultsKey)
            return nil
        }
    }

    /// Token goes to the Keychain only. If the Keychain refuses, it lives in memory for this session and is never written to a file.
    func saveToken(_ raw: String) {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        sessionToken = nil
        tokenStorageNote = nil
        guard !t.isEmpty else {
            keyStore.removeKey(for: Self.tokenAccount)
            problem = .notConfigured
            return
        }
        AppLog.shared.addSecret(t)
        do { try keyStore.setKey(t, for: Self.tokenAccount) } catch {
            sessionToken = t
            tokenStorageNote = "The Keychain refused the token. It is kept for this session only."
            AppLog.shared.log("Keychain refused the dashboard token; kept in memory for this session", level: .warning)
        }
        problem = nil
    }

    private func makeAPI() -> (any DashboardAPI)? {
        guard hasToken, let token else { problem = .notConfigured; return nil }
        switch endpoint {
        case .failure(let p):
            problem = .other(p.errorDescription ?? "Invalid dashboard address")
            return nil
        case .success(let url):
            return factory(url, token)
        }
    }

    // MARK: reads

    /// One full read: cards, then quotas and logins. Nothing here changes state on the server.
    func refresh(force: Bool = false) async {
        guard let api = makeAPI() else { return }
        loading = true
        defer { loading = false }
        do {
            snapshot = try await api.dashboard(refresh: force)
            problem = nil
        } catch {
            problem = .from(error)
            noteRateLimit()
            return
        }
        rateLimitedUntil = nil
        await refreshSlow(api, force: force)
    }

    private func refreshSlow(_ api: any DashboardAPI, force: Bool) async {
        async let q = try? api.quotas(refresh: force)
        async let c = try? api.checks(refresh: force)
        let (qq, cc) = await (q, c)
        if let qq { quotas = qq }
        if let cc { checks = cc }
        // Quotas and logins are slow server-side: while any is still "pending", look again on the next pass.
        // A failed read (for example a slow checks call) waits the normal 30 s instead of being re-asked every pass.
        let stillPending = qq?.pending == true
        lastSlowRefresh = stillPending ? nil : .now
    }

    /// One pass of the polling loop: job progress every pass, cards every few passes while a job runs.
    func pollOnce() async {
        pollPass += 1
        // Never hammer a dashboard that already said no: a wrong token waits for a new token or a manual refresh,
        // and a rate limit waits a minute. Either would otherwise lock the phone out for longer.
        if problem == .wrongToken { return }
        if let until = rateLimitedUntil, until > .now { return }
        guard let api = makeAPI() else { return }
        for target in Self.targets { await pollJob(target, api: api) }
        let busy = hasActiveJob
        if !busy || pollPass % 3 == 0 {
            do { snapshot = try await api.dashboard(refresh: false); problem = nil } catch { problem = .from(error); noteRateLimit(); return }
            if lastSlowRefresh.map({ Date.now.timeIntervalSince($0) > 30 }) ?? true { await refreshSlow(api, force: false) }
        }
    }

    private func noteRateLimit() {
        if case .rateLimited = problem { rateLimitedUntil = .now.addingTimeInterval(60) }
    }

    var hasActiveJob: Bool { jobs.values.contains { !$0.isFinished } }

    /// Run until cancelled. The view owns the task, so leaving the tab or backgrounding the app stops all polling.
    func run() async {
        while !Task.isCancelled {
            await pollOnce()
            try? await Task.sleep(for: hasActiveJob ? .seconds(1.5) : .seconds(5))
        }
    }

    private func pollJob(_ target: String, api: any DashboardAPI) async {
        guard let job = jobs[target], !job.isFinished else { return }
        do {
            let j = try await api.job(job.id, since: job.next)
            var updated = job
            updated.state = j.state
            updated.lines = Array((job.lines + j.lines).suffix(200))
            updated.next = j.next
            updated.prompt = j.prompt
            updated.ok = j.ok
            updated.error = j.resultError
            jobs[target] = updated
            if updated.isFinished { Task { await self.refresh(force: true) } }
        } catch {
            let p = LauncherProblem.from(error)
            if case .other = p { jobs[target]?.state = "failed"; jobs[target]?.error = p.message } else { problem = p }
        }
    }

    func loadLog(target: String, source: String) async {
        guard let api = makeAPI() else { return }
        logError = nil
        do {
            log = try await api.logs(target: target, source: source, lines: 200)
            if let l = log, !l.ok, !l.error.isEmpty { logError = l.error }
        } catch {
            log = nil
            logError = LauncherProblem.from(error).message
        }
    }

    // MARK: actions (each one is a deliberate tap; the view confirms Stop)

    func start(_ target: String, options: DashboardStartOptions) async { await act(target, action: "start") { try await $0.start(target: target, options: options) } }
    func restart(_ target: String, options: DashboardStartOptions) async { await act(target, action: "restart") { try await $0.restart(target: target, options: options) } }
    func stop(_ target: String) async { await act(target, action: "stop") { try await $0.stop(target: target) } }
    /// Colab only: get and set up a GPU session now, start the backend later.
    func provision(_ target: String) async { await act(target, action: "provision") { try await $0.provision(target: target) } }
    func login(_ target: String) async { await act(target, action: "login") { try await $0.login(target: target) } }

    private func act(_ target: String, action: String, _ call: (any DashboardAPI) async throws -> String) async {
        guard Self.targets.contains(target), let api = makeAPI() else { return }
        actionErrors[target] = nil
        do {
            let id = try await call(api)
            jobs[target] = LauncherJob(id: id, action: action, state: "running")
            await pollJob(target, api: api)
        } catch {
            let p = LauncherProblem.from(error)
            switch p {
            case .wrongToken, .unreachable: problem = p
            default: actionErrors[target] = p.message
            }
        }
    }

    /// Paste the sign-in code or token into the login relay.
    func answer(_ target: String, value: String) async {
        guard let api = makeAPI(), let job = jobs[target] else { return }
        do {
            try await api.answer(job: job.id, value: value)
            jobs[target]?.prompt = nil
            jobs[target]?.state = "running"
        } catch {
            actionErrors[target] = LauncherProblem.from(error).message
        }
    }

    func cancel(_ target: String) async {
        guard let api = makeAPI(), let job = jobs[target] else { return }
        do { try await api.cancel(job: job.id) } catch { actionErrors[target] = LauncherProblem.from(error).message }
    }

    func dismissJob(_ target: String) { jobs[target] = nil }

    // MARK: use as backend

    /// Add the card's tunnel URL to the Backends list (or select the existing entry) and return its id.
    @discardableResult
    func useAsBackend(_ target: String, in store: BackendStore) -> UUID? {
        guard let text = snapshot?.targets[target]?.url, let url = BackendProfile.parse(text) else { return nil }
        let normalized = url.absoluteString.lowercased()
        if let existing = store.profiles.first(where: { $0.url?.absoluteString.lowercased() == normalized }) {
            store.selectedID = existing.id
            return existing.id
        }
        let kind: BackendProfile.Kind = target == "colab" ? .colab : .kaggle
        let profile = BackendProfile(name: target == "colab" ? "Colab (dashboard)" : "Kaggle (dashboard)", urlString: normalized, kind: kind)
        store.add(profile)
        store.selectedID = profile.id
        return profile.id
    }
}
