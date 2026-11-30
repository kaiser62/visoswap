import Foundation

// MARK: - models
//
// Shapes of the launcher web dashboard (tools/launchers/webui/app.py, dashboard.py). Every field is optional
// or defaulted: the dashboard adds fields over time and a card must not vanish because one is missing.

public struct DashboardHealth: Decodable, Sendable, Equatable {
    public var status: String?
    public var concurrency: Int?
    public var auth: String?
    /// "on" or "off": `off` = API only (VISOSWAP_WEBUI=off on the backend).
    public var webui: String?
    public var defaultBackend: String?
    public var version: String?
    public var ffmpeg: Bool?
    public var ytdlp: Bool?
}

public struct DashboardTarget: Decodable, Sendable, Equatable {
    public var target: String?
    /// down, orphan, starting, queued, running, healthy, stopping, error, unknown.
    public var state: String
    public var stateHelp: String?
    public var rawState: String?
    public var pending: Bool
    public var summary: String
    public var error: String
    public var next: String
    public var url: String?
    public var healthy: Bool
    public var busy: Bool
    public var busyAction: String?
    public var ageS: Double?
    public var health: DashboardHealth?
    public var concurrency: Int?
    public var auth: String?
    /// "on" or "off": the target reports it itself when health cannot be read (fake mode).
    public var webui: String?
    public var gpu: String?
    public var uptimeS: Int?
    public var maxMinutes: Int?
    public var timeLeftS: Int?
    public var warnings: [String]
    /// Set when state == "orphan": the assigned endpoint the dashboard cannot manage yet.
    public var orphanEndpoint: String?
    public var adoptable: Bool?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        target = try? c.decodeIfPresent(String.self, forKey: .target)
        state = (try? c.decodeIfPresent(String.self, forKey: .state)) ?? "unknown"
        stateHelp = try? c.decodeIfPresent(String.self, forKey: .stateHelp)
        rawState = try? c.decodeIfPresent(String.self, forKey: .rawState)
        pending = (try? c.decodeIfPresent(Bool.self, forKey: .pending)) ?? false
        summary = (try? c.decodeIfPresent(String.self, forKey: .summary)) ?? ""
        error = (try? c.decodeIfPresent(String.self, forKey: .error)) ?? ""
        next = (try? c.decodeIfPresent(String.self, forKey: .next)) ?? ""
        url = try? c.decodeIfPresent(String.self, forKey: .url)
        healthy = (try? c.decodeIfPresent(Bool.self, forKey: .healthy)) ?? false
        busy = (try? c.decodeIfPresent(Bool.self, forKey: .busy)) ?? false
        busyAction = try? c.decodeIfPresent(String.self, forKey: .busyAction)
        ageS = try? c.decodeIfPresent(Double.self, forKey: .ageS)
        health = try? c.decodeIfPresent(DashboardHealth.self, forKey: .health)
        concurrency = try? c.decodeIfPresent(Int.self, forKey: .concurrency)
        auth = try? c.decodeIfPresent(String.self, forKey: .auth)
        webui = try? c.decodeIfPresent(String.self, forKey: .webui)
        gpu = try? c.decodeIfPresent(String.self, forKey: .gpu)
        uptimeS = try? c.decodeIfPresent(Int.self, forKey: .uptimeS)
        maxMinutes = try? c.decodeIfPresent(Int.self, forKey: .maxMinutes)
        timeLeftS = try? c.decodeIfPresent(Int.self, forKey: .timeLeftS)
        warnings = (try? c.decodeIfPresent([String].self, forKey: .warnings)) ?? []
        orphanEndpoint = try? c.decodeIfPresent(String.self, forKey: .orphanEndpoint)
        adoptable = try? c.decodeIfPresent(Bool.self, forKey: .adoptable)
    }

    private enum Keys: String, CodingKey {
        case target, state, stateHelp, rawState, pending, summary, error, next, url, healthy, busy, busyAction
        case ageS, health, concurrency, auth, webui, gpu, uptimeS, maxMinutes, timeLeftS, warnings
        case orphanEndpoint, adoptable
    }
}

public struct DashboardSnapshot: Decodable, Sendable, Equatable {
    public var targets: [String: DashboardTarget]
    public var pending: Bool
    public var fake: Bool

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        targets = (try? c.decodeIfPresent([String: DashboardTarget].self, forKey: .targets)) ?? [:]
        pending = (try? c.decodeIfPresent(Bool.self, forKey: .pending)) ?? false
        fake = (try? c.decodeIfPresent(Bool.self, forKey: .fake)) ?? false
    }

    private enum Keys: String, CodingKey { case targets, pending, fake }
}

public struct QuotaAmount: Decodable, Sendable, Equatable {
    public var used: Double?
    public var remaining: Double?
    public var total: Double?
    public var refreshAt: String?
}

public struct DashboardQuota: Decodable, Sendable, Equatable {
    public var available: Bool
    public var pending: Bool
    public var summary: String
    /// nil, "low" or "empty".
    public var warn: String?
    public var warnText: String
    public var loginRequired: Bool
    /// Kaggle weekly GPU hours.
    public var gpu: QuotaAmount?
    public var percentLeft: Int?
    /// Colab compute units.
    public var balance: Double?
    public var rate: Double?
    public var hoursLeft: Double?
    public var ageS: Double?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        available = (try? c.decodeIfPresent(Bool.self, forKey: .available)) ?? false
        pending = (try? c.decodeIfPresent(Bool.self, forKey: .pending)) ?? false
        summary = (try? c.decodeIfPresent(String.self, forKey: .summary)) ?? ""
        warn = try? c.decodeIfPresent(String.self, forKey: .warn)
        warnText = (try? c.decodeIfPresent(String.self, forKey: .warnText)) ?? ""
        loginRequired = (try? c.decodeIfPresent(Bool.self, forKey: .loginRequired)) ?? false
        gpu = try? c.decodeIfPresent(QuotaAmount.self, forKey: .gpu)
        percentLeft = try? c.decodeIfPresent(Int.self, forKey: .percentLeft)
        balance = try? c.decodeIfPresent(Double.self, forKey: .balance)
        rate = try? c.decodeIfPresent(Double.self, forKey: .rate)
        hoursLeft = try? c.decodeIfPresent(Double.self, forKey: .hoursLeft)
        ageS = try? c.decodeIfPresent(Double.self, forKey: .ageS)
    }

    private enum Keys: String, CodingKey {
        case available, pending, summary, warn, warnText, loginRequired, gpu, percentLeft, balance, rate, hoursLeft, ageS
    }
}

public struct QuotaSnapshot: Decodable, Sendable, Equatable {
    public var quotas: [String: DashboardQuota]
    public var pending: Bool

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        var out: [String: DashboardQuota] = [:]
        for key in c.allKeys where key.stringValue != "pending" {
            if let q = try? c.decode(DashboardQuota.self, forKey: key) { out[key.stringValue] = q }
        }
        quotas = out
        pending = (try? c.decodeIfPresent(Bool.self, forKey: AnyKey("pending"))) ?? false
    }
}

public struct DashboardCheck: Decodable, Sendable, Equatable, Identifiable {
    public var id: String
    public var service: String
    /// ok, missing, invalid, ...
    public var state: String
    public var detail: String
    public var fix: String
    public var runnable: Bool
    public var blocking: Bool

    public var isOK: Bool { state == "ok" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString
        service = (try? c.decodeIfPresent(String.self, forKey: .service)) ?? id
        state = (try? c.decodeIfPresent(String.self, forKey: .state)) ?? "unknown"
        detail = (try? c.decodeIfPresent(String.self, forKey: .detail)) ?? ""
        fix = (try? c.decodeIfPresent(String.self, forKey: .fix)) ?? ""
        runnable = (try? c.decodeIfPresent(Bool.self, forKey: .runnable)) ?? false
        blocking = (try? c.decodeIfPresent(Bool.self, forKey: .blocking)) ?? false
    }

    private enum Keys: String, CodingKey { case id, service, state, detail, fix, runnable, blocking }
}

public struct DashboardTargetChecks: Decodable, Sendable, Equatable {
    public var ok: Bool
    public var summary: String
    public var checks: [DashboardCheck]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        ok = (try? c.decodeIfPresent(Bool.self, forKey: .ok)) ?? true
        summary = (try? c.decodeIfPresent(String.self, forKey: .summary)) ?? ""
        checks = (try? c.decodeIfPresent([DashboardCheck].self, forKey: .checks)) ?? []
    }

    private enum Keys: String, CodingKey { case ok, summary, checks }
}

public struct ChecksSnapshot: Decodable, Sendable, Equatable {
    public var targets: [String: DashboardTargetChecks]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        targets = (try? c.decodeIfPresent([String: DashboardTargetChecks].self, forKey: .targets)) ?? [:]
    }

    private enum Keys: String, CodingKey { case targets }
}

public struct DashboardLogTail: Decodable, Sendable, Equatable {
    public var target: String
    public var source: String
    public var ok: Bool
    public var error: String
    public var lines: [String]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        target = (try? c.decodeIfPresent(String.self, forKey: .target)) ?? ""
        source = (try? c.decodeIfPresent(String.self, forKey: .source)) ?? ""
        ok = (try? c.decodeIfPresent(Bool.self, forKey: .ok)) ?? false
        error = (try? c.decodeIfPresent(String.self, forKey: .error)) ?? ""
        lines = (try? c.decodeIfPresent([String].self, forKey: .lines)) ?? []
    }

    private enum Keys: String, CodingKey { case target, source, ok, error, lines }
}

/// A login relay asking for a pasted value.
public struct DashboardPrompt: Decodable, Sendable, Equatable {
    /// "code" (a sign-in code) or "secret".
    public var kind: String
    public var msg: String
    /// A Google sign-in page to open, already restricted to https accounts.google.com by the dashboard.
    public var url: String?

    public init(kind: String, msg: String, url: String? = nil) { self.kind = kind; self.msg = msg; self.url = url }
}

public struct DashboardJob: Decodable, Sendable, Equatable {
    public var id: String
    public var target: String
    public var action: String
    /// running, waiting (for input), done, failed.
    public var state: String
    public var lines: [String]
    /// Pass back as `since` to read only new lines.
    public var next: Int
    public var ok: Bool?
    public var resultError: String?
    public var prompt: DashboardPrompt?

    public var isFinished: Bool { state == "done" || state == "failed" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decode(String.self, forKey: .id)
        target = (try? c.decodeIfPresent(String.self, forKey: .target)) ?? ""
        action = (try? c.decodeIfPresent(String.self, forKey: .action)) ?? ""
        state = (try? c.decodeIfPresent(String.self, forKey: .state)) ?? "running"
        lines = (try? c.decodeIfPresent([String].self, forKey: .lines)) ?? []
        next = (try? c.decodeIfPresent(Int.self, forKey: .next)) ?? lines.count
        prompt = try? c.decodeIfPresent(DashboardPrompt.self, forKey: .prompt)
        if let r = try? c.decodeIfPresent([String: JSONScalar].self, forKey: .result) {
            ok = r["ok"]?.bool
            resultError = r["error"]?.string
        }
    }

    private enum Keys: String, CodingKey { case id, target, action, state, lines, next, result, prompt }
}

/// Enough of a JSON value to read `ok` and `error` out of a job result without modelling all of it.
struct JSONScalar: Decodable, Sendable {
    var bool: Bool?
    var string: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        bool = try? c.decode(Bool.self)
        string = try? c.decode(String.self)
    }
}

struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ s: String) { stringValue = s }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

// MARK: - start options

/// Fixed option lists of the dashboard (argspec.py). Nothing free-form is ever sent.
public struct DashboardStartOptions: Sendable, Equatable {
    public static let gpus = ["L4", "T4"]
    public static let concurrencies = ["auto", "1", "2", "3", "4", "6", "8"]

    public var gpu: String?
    public var concurrency: String?
    public var profile: Bool?
    /// "keep", "on" or "off".
    public var apiKey: String?
    /// "keep", "on" or "off". `off` = API only: no page at all, and the key is mandatory.
    public var webui: String?

    public init(gpu: String? = nil, concurrency: String? = nil, profile: Bool? = nil, apiKey: String? = nil,
                webui: String? = nil) {
        self.gpu = gpu; self.concurrency = concurrency; self.profile = profile; self.apiKey = apiKey
        self.webui = webui
    }

    /// The `options` object of the request, restricted to the dashboard's own value sets. `gpu` is Colab-only.
    func payload(target: String) -> [String: Any] {
        var o: [String: Any] = [:]
        if target == "colab", let gpu, Self.gpus.contains(gpu) { o["gpu"] = gpu }
        if let c = concurrency, Self.concurrencies.contains(c) { o["concurrency"] = c == "auto" ? "auto" : Int(c)! }
        if let profile { o["profile"] = profile }
        let off = webui == "off"
        if let k = apiKey, ["keep", "on", "off"].contains(k), !off { o["api_key"] = k }
        // `webui` is only sent when it asks for something. The dashboard allowlist varies by release --
        // a backend older than this app answers "unknown option" and refuses the whole launch -- so the
        // default ("keep") stays off the wire and an unset option can never break a start.
        if let w = webui, w != "keep", ["on", "off"].contains(w) { o["webui"] = w }
        // The dashboard refuses webui=off with api_key=off, so do not send the pair:
        // API only turns the key on. `keep` is fine, the dashboard forces the key too.
        if off { o["api_key"] = "on" }
        return o
    }
}

// MARK: - endpoint validation

public enum DashboardEndpoint {
    public enum Problem: Error, Equatable, LocalizedError {
        case invalid
        case plainHTTPOffLAN

        public var errorDescription: String? {
            switch self {
            case .invalid: return "Enter an address like http://192.168.1.140:8765"
            case .plainHTTPOffLAN: return "Plain http is only allowed for addresses on your own network (192.168.x.x, 10.x.x.x, .local). Use https for anything else."
            }
        }
    }

    /// Parse the user's text. Bare `host:port` is read as http. Plain http is refused for hosts that are not on the LAN,
    /// because the dashboard token would travel in clear text across the internet.
    public static func parse(_ text: String) -> Result<URL, Problem> {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return .failure(.invalid) }
        if !s.contains("://") { s = "http://" + s }
        guard var c = URLComponents(string: s), let host = c.host, !host.isEmpty,
              let scheme = c.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return .failure(.invalid) }
        c.path = ""; c.query = nil; c.fragment = nil; c.user = nil; c.password = nil
        if scheme == "http" && !isLocalHost(host) { return .failure(.plainHTTPOffLAN) }
        guard let url = c.url else { return .failure(.invalid) }
        return .success(url)
    }

    public static func isLocalHost(_ rawHost: String) -> Bool {
        let host = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".localhost") || host == "::1" { return true }
        if !host.contains(".") && !host.contains(":") { return true }     // unqualified name
        let p = host.split(separator: ".").compactMap { Int($0) }
        guard p.count == 4, p.allSatisfy({ (0...255).contains($0) }) else { return false }
        return p[0] == 10 || p[0] == 127 || (p[0] == 192 && p[1] == 168) || (p[0] == 172 && (16...31).contains(p[1]))
            || (p[0] == 169 && p[1] == 254)
    }
}

// MARK: - client

/// Client for the launcher dashboard (`Authorization: Bearer <token>`). The token is sent only to the dashboard's own origin
/// and never appears in errors, `description` or logs.
public final class DashboardClient: @unchecked Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let baseURL: URL
    private let token: String
    private let session: URLSession
    private let decoder = JSONDecoder()

    public init(baseURL: URL, token: String, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        self.session = session
        decoder.keyDecodingStrategy = .convertFromSnakeCase
    }

    public var description: String { "DashboardClient(\(baseURL.absoluteString), token: ***)" }
    public var debugDescription: String { description }

    // MARK: reads (safe: never start or stop anything)

    public func dashboard(refresh: Bool = false) async throws -> DashboardSnapshot {
        try await get("/api/dashboard", query: refresh ? [("refresh", "1")] : [])
    }

    public func quotas(refresh: Bool = false) async throws -> QuotaSnapshot {
        try await get("/api/quotas", query: refresh ? [("refresh", "1")] : [])
    }

    public func checks(refresh: Bool = false) async throws -> ChecksSnapshot {
        try await get("/api/checks", query: refresh ? [("refresh", "1")] : [])
    }

    /// `source`: "job" (the dashboard's own action log), or a remote one (Kaggle "kernel"; Colab "uvicorn", "tunnel", "both").
    public func logs(target: String, source: String, lines: Int = 200) async throws -> DashboardLogTail {
        let n = min(max(lines, 10), 1000)
        return try await get("/api/logs/\(target)/\(source)", query: [("lines", String(n))], timeout: 190)
    }

    public func job(_ id: String, since: Int = 0) async throws -> DashboardJob {
        try await get("/api/jobs/\(id)", query: since > 0 ? [("since", String(since))] : [])
    }

    // MARK: actions (these change real state: callers confirm first)

    /// Start a launcher job. Returns the job id to poll.
    @discardableResult
    public func start(target: String, options: DashboardStartOptions = .init()) async throws -> String {
        try await action(target: target, action: "start", body: ["options": options.payload(target: target)])
    }

    @discardableResult
    public func restart(target: String, options: DashboardStartOptions = .init()) async throws -> String {
        try await action(target: target, action: "restart", body: ["options": options.payload(target: target)])
    }

    /// Obtain and provision a GPU without starting the backend (`--setup`). Colab only: capacity is the
    /// scarce resource, so holding a session before it is needed avoids racing for one at start time.
    @discardableResult
    public func provision(target: String) async throws -> String {
        try await action(target: target, action: "provision", body: ["options": [:]])
    }

    /// Stop always sends `confirm: true`; the UI asks the person first.
    @discardableResult
    public func stop(target: String) async throws -> String {
        try await action(target: target, action: "stop", body: ["confirm": true])
    }

    /// Open the login relay for a target. The job then waits for `answer(job:value:)`.
    @discardableResult
    public func login(target: String) async throws -> String {
        try await action(target: target, action: "login", body: [:])
    }

    /// Paste a code or token into the login job. The dashboard writes it to the launcher's stdin and nowhere else.
    public func answer(job: String, value: String) async throws {
        _ = try await send("POST", "/api/jobs/\(job)/input", body: ["value": value.trimmingCharacters(in: .whitespacesAndNewlines)])
    }

    public func cancel(job: String) async throws {
        _ = try await send("POST", "/api/jobs/\(job)/cancel", body: [:])
    }

    // MARK: transport

    private struct JobStarted: Decodable { var job: String }

    private func action(target: String, action: String, body: [String: Any]) async throws -> String {
        guard Self.isSafeSegment(target), Self.isSafeSegment(action) else {
            throw APIError(status: 0, message: "Invalid target or action", kind: .http)
        }
        let data = try await send("POST", "/api/targets/\(target)/\(action)", body: body)
        do { return try decoder.decode(JobStarted.self, from: data).job } catch { throw APIError.decoding(error) }
    }

    private static func isSafeSegment(_ s: String) -> Bool {
        !s.isEmpty && s.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    private func get<T: Decodable>(_ path: String, query: [(String, String)] = [], timeout: TimeInterval = 30) async throws -> T {
        let data = try await send("GET", path, query: query, timeout: timeout)
        do { return try decoder.decode(T.self, from: data) } catch { throw APIError.decoding(error) }
    }

    private func send(_ method: String, _ path: String, query: [(String, String)] = [], body: [String: Any]? = nil,
                      timeout: TimeInterval = 30) async throws -> Data {
        var c = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        c.path = path
        if !query.isEmpty { c.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } }
        guard let url = c.url else { throw APIError(status: 0, message: "Invalid dashboard address", kind: .http) }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        do {
            let (data, resp) = try await session.data(for: req)
            if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw Self.map(status: http.statusCode, data: data, headers: http.allHeaderFields)
            }
            return data
        } catch let e as APIError {
            throw e
        } catch let e as URLError where e.code != .cancelled {
            throw APIError.from(e)
        }
    }

    /// 401 stays `.unauthorized` (wrong token); 429 and 409 keep the dashboard's own message ("too many ...", "already has a running action").
    private static func map(status: Int, data: Data, headers: [AnyHashable: Any]) -> APIError {
        var e = APIError.from(status: status, data: data, headers: headers)
        if status == 401 { e.message = "The dashboard rejected the token." }
        return e
    }
}
