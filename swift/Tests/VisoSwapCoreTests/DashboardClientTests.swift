import Foundation
import Testing
@testable import VisoSwapCore

@Suite("DashboardClient")
struct DashboardClientTests {
    static let token = "tok-SECRET-0123456789"

    private func make(_ handler: @escaping MockURLProtocol.Handler) -> (MockServer, DashboardClient) {
        let s = MockServer.make(port: 8765, handler)
        return (s, DashboardClient(baseURL: s.baseURL, token: Self.token, session: s.session))
    }

    // MARK: reads

    @Test func dashboardDecodesCardsAndSendsBearer() async throws {
        let (s, c) = make { _ in .json(DashboardFixtures.dashboard) }
        let snap = try await c.dashboard()
        #expect(snap.fake)
        let k = try #require(snap.targets["kaggle"])
        #expect(k.state == "healthy" && k.healthy && k.url == "https://kaggle.example.org")
        #expect(k.health?.concurrency == 3 && k.health?.auth == "required")
        #expect(k.gpu == "T4 x2 (requested)" && k.uptimeS != nil && !k.warnings.isEmpty)
        let colab = try #require(snap.targets["colab"])
        #expect(colab.state == "down" && !colab.healthy && colab.health == nil && colab.uptimeS == nil)
        let req = try #require(s.requests.first)
        #expect(req.method == "GET" && req.url.path == "/api/dashboard")
        #expect(req.headers["Authorization"] == "Bearer \(Self.token)")
    }

    @Test func dashboardToleratesMissingAndWrongTypedFields() async throws {
        let (_, c) = make { _ in .json(#"{"targets":{"colab":{"state":5,"uptime_s":"soon","warnings":"x"}}}"#) }
        let t = try #require(try await c.dashboard().targets["colab"])
        #expect(t.state == "unknown" && t.uptimeS == nil && t.warnings.isEmpty && !t.healthy)
    }

    @Test func dashboardDecodesAnUntrackedGpuCard() async throws {
        // the dashboard reports a Colab runtime that exists on the server but not in the CLI's store
        let body = #"""
        {"targets":{"colab":{"state":"orphan","state_help":"a GPU is assigned but nothing tracks it","healthy":false,
          "busy":false,"warnings":["A Colab GPU is assigned on the server but this dashboard has no session for it."],
          "orphan_endpoint":"gpu-l4-s-x","adoptable":true,"pending":false,"summary":"","error":"","next":""}}}
        """#
        let (_, c) = make { _ in .json(body) }
        let t = try #require(try await c.dashboard().targets["colab"])
        #expect(t.state == "orphan" && !t.healthy && !t.busy)
        #expect(t.orphanEndpoint == "gpu-l4-s-x" && t.adoptable == true)
        #expect(t.warnings.count == 1 && t.url == nil)
        // absent fields stay absent rather than becoming a guess
        let (_, plain) = make { _ in .json(DashboardFixtures.dashboard) }
        let p = try #require(try await plain.dashboard().targets["colab"])
        #expect(p.orphanEndpoint == nil && p.adoptable == nil)
    }

    @Test func refreshFlagIsSentAsQuery() async throws {
        let (s, c) = make { _ in .json(DashboardFixtures.dashboard) }
        _ = try await c.dashboard(refresh: true)
        #expect(s.requests.first?.url.query == "refresh=1")
    }

    @Test func quotasDecodeKaggleHoursAndColabLogin() async throws {
        let (s, c) = make { _ in .json(DashboardFixtures.quotas) }
        let q = try await c.quotas()
        let k = try #require(q.quotas["kaggle"])
        #expect(k.available && k.gpu?.remaining == 18.92 && k.gpu?.total == 30 && k.gpu?.refreshAt == "2026-11-28T00:00:00+00:00")
        #expect(k.percentLeft == 63)
        let colab = try #require(q.quotas["colab"])
        #expect(!colab.available && colab.loginRequired)
        #expect(q.quotas["pending"] == nil && q.pending)
        #expect(s.requests.first?.url.path == "/api/quotas")
    }

    @Test func quotaWithColabBalance() async throws {
        let (_, c) = make { _ in .json(#"{"colab":{"available":true,"pending":false,"summary":"x","warn":"low","warn_text":"Only 8 units","balance":8.0,"rate":2.0,"hours_left":4.0,"unit":"units"},"pending":false}"#) }
        let q = try #require(try await c.quotas().quotas["colab"])
        #expect(q.balance == 8 && q.rate == 2 && q.hoursLeft == 4 && q.warn == "low" && q.warnText == "Only 8 units")
    }

    @Test func checksDecodeLoginStates() async throws {
        let (s, c) = make { _ in .json(DashboardFixtures.checks) }
        let snap = try await c.checks()
        let kaggle = try #require(snap.targets["kaggle"])
        #expect(kaggle.checks.first { $0.id == "kaggle.auth" }?.isOK == true)
        let colab = try #require(snap.targets["colab"])
        let login = try #require(colab.checks.first { $0.id == "colab.login" })
        #expect(!login.isOK && login.blocking && login.runnable && login.detail == "not logged in")
        #expect(s.requests.first?.url.path == "/api/checks")
    }

    @Test func logsClampLinesAndDecode() async throws {
        let (s, c) = make { _ in .json(DashboardFixtures.logs) }
        let tail = try await c.logs(target: "kaggle", source: "job", lines: 5)
        #expect(tail.ok && tail.lines.count == 10 && tail.lines.first?.contains("kaggle start") == true)
        #expect(s.requests.first?.url.path == "/api/logs/kaggle/job")
        #expect(s.requests.first?.url.query == "lines=10")
        _ = try await c.logs(target: "colab", source: "both", lines: 99_999)
        #expect(s.requests.last?.url.query == "lines=1000")
    }

    @Test func jobDecodesFailureAndPrompt() async throws {
        let (s, c) = make { req in
            req.url.path.hasSuffix("8f54de72d532") ? .json(DashboardFixtures.jobWaiting) : .json(DashboardFixtures.jobFailed)
        }
        let failed = try await c.job("c2023e75380f")
        #expect(failed.state == "failed" && failed.isFinished && failed.ok == false && failed.resultError == "colab login: not logged in")
        let waiting = try await c.job("8f54de72d532", since: 4)
        #expect(waiting.state == "waiting" && !waiting.isFinished)
        #expect(waiting.prompt?.kind == "code" && waiting.prompt?.url?.hasPrefix("https://accounts.google.com/") == true)
        #expect(s.requests.last?.url.query == "since=4")
    }

    // MARK: actions

    @Test func startSendsOnlyAllowedOptions() async throws {
        let (s, c) = make { _ in .json(#"{"job":"abc123"}"#) }
        let id = try await c.start(target: "colab", options: .init(gpu: "L4", concurrency: "4", profile: false, apiKey: "on"))
        #expect(id == "abc123")
        let req = try #require(s.requests.first)
        #expect(req.method == "POST" && req.url.path == "/api/targets/colab/start")
        #expect(req.headers["Content-Type"] == "application/json")
        let body = try #require(try JSONSerialization.jsonObject(with: req.body) as? [String: Any])
        let o = try #require(body["options"] as? [String: Any])
        #expect(o["gpu"] as? String == "L4" && o["concurrency"] as? Int == 4 && o["profile"] as? Bool == false && o["api_key"] as? String == "on")
    }

    @Test func provisionSendsAnEmptyOptionsObject() async throws {
        // --setup takes no options: a held GPU is whatever colab.env/env says, never a client-chosen flag
        let (s, c) = make { _ in .json(#"{"job":"hold1"}"#) }
        let id = try await c.provision(target: "colab")
        #expect(id == "hold1")
        let req = try #require(s.requests.first)
        #expect(req.method == "POST" && req.url.path == "/api/targets/colab/provision")
        let body = try #require(try JSONSerialization.jsonObject(with: req.body) as? [String: Any])
        #expect((body["options"] as? [String: Any])?.isEmpty == true)
    }

    @Test func invalidOptionValuesAreDroppedAndKaggleHasNoGPU() async throws {
        let (s, c) = make { _ in .json(#"{"job":"j"}"#) }
        _ = try await c.restart(target: "kaggle", options: .init(gpu: "L4", concurrency: "99", apiKey: "rm -rf"))
        let req = try #require(s.requests.first)
        #expect(req.url.path == "/api/targets/kaggle/restart")
        let body = try #require(try JSONSerialization.jsonObject(with: req.body) as? [String: Any])
        #expect((body["options"] as? [String: Any])?.isEmpty == true)
    }

    @Test func aKeptWebUIIsNeverSentSoAnOlderDashboardStillStarts() async throws {
        // The dashboard's option allowlist differs by release: a backend without `webui` answers
        // "unknown option" and refuses the whole launch. "keep" therefore stays off the wire.
        let (s, c) = make { _ in .json(#"{"job":"j"}"#) }
        _ = try await c.start(target: "colab", options: .init(gpu: "L4", webui: "keep"))
        let req = try #require(s.requests.first)
        let body = try #require(try JSONSerialization.jsonObject(with: req.body) as? [String: Any])
        let o = try #require(body["options"] as? [String: Any])
        #expect(o["webui"] == nil)
        #expect(o["gpu"] as? String == "L4")          // everything else still goes through
    }

    @Test func apiOnlyForcesTheAccessKeyOn() async throws {
        // webui=off with api_key=off is the one pair the dashboard refuses, so the
        // payload never carries it: API only implies the key.
        for key in ["off", "keep", nil] as [String?] {
            let (s, c) = make { _ in .json(#"{"job":"j"}"#) }
            _ = try await c.start(target: "colab", options: .init(apiKey: key, webui: "off"))
            let req = try #require(s.requests.first)
            let body = try #require(try JSONSerialization.jsonObject(with: req.body) as? [String: Any])
            let o = try #require(body["options"] as? [String: Any])
            #expect(o["webui"] as? String == "off")
            #expect(o["api_key"] as? String == "on", "api_key=\(key ?? "nil") must become on when API only")
        }
        // Web UI left on (or kept) passes the key choice through untouched.
        let (s2, c2) = make { _ in .json(#"{"job":"j"}"#) }
        _ = try await c2.start(target: "colab", options: .init(apiKey: "off", webui: "on"))
        let req2 = try #require(s2.requests.first)
        let b2 = try #require(try JSONSerialization.jsonObject(with: req2.body) as? [String: Any])
        let o2 = try #require(b2["options"] as? [String: Any])
        #expect(o2["api_key"] as? String == "off" && o2["webui"] as? String == "on")
    }

    @Test func unknownWebUIOptionIsDropped() async throws {
        let (s, c) = make { _ in .json(#"{"job":"j"}"#) }
        _ = try await c.start(target: "kaggle", options: .init(webui: "off!"))
        let req = try #require(s.requests.first)
        let body = try #require(try JSONSerialization.jsonObject(with: req.body) as? [String: Any])
        #expect((body["options"] as? [String: Any])?["webui"] == nil)
    }

    @Test func cardReportsTheModeFromHealthOrTheTarget() async throws {
        // Health wins when it is there; a target that reports it itself (fake mode,
        // or a kernel too old to answer health) still fills the row.
        let withHealth = try JSONDecoder().decode(DashboardTarget.self, from: Data(#"""
        {"state":"healthy","pending":false,"summary":"","error":"","next":"","healthy":true,"busy":false,"warnings":[],
         "webui":"on","health":{"status":"ok","auth":"required","webui":"off"}}
        """#.utf8))
        #expect(withHealth.health?.webui == "off" && withHealth.webui == "on")
        let targetOnly = try JSONDecoder().decode(DashboardTarget.self, from: Data(#"""
        {"state":"healthy","pending":false,"summary":"","error":"","next":"","healthy":true,"busy":false,"warnings":[],
         "webui":"off"}
        """#.utf8))
        #expect(targetOnly.health == nil && targetOnly.webui == "off")
    }

    @Test func stopAlwaysConfirms() async throws {
        let (s, c) = make { _ in .json(#"{"job":"stopjob"}"#) }
        _ = try await c.stop(target: "kaggle")
        let req = try #require(s.requests.first)
        #expect(req.url.path == "/api/targets/kaggle/stop")
        let body = try #require(try JSONSerialization.jsonObject(with: req.body) as? [String: Any])
        #expect(body["confirm"] as? Bool == true)
    }

    @Test func targetNamesCannotInjectPaths() async {
        let (s, c) = make { _ in .json(#"{"job":"j"}"#) }
        await #expect(throws: APIError.self) { try await c.start(target: "colab/../../x") }
        #expect(s.requests.isEmpty)
    }

    @Test func loginAnswerAndCancel() async throws {
        let (s, c) = make { req in req.url.path.hasSuffix("/login") ? .json(#"{"job":"lj"}"#) : .json(#"{"ok":true}"#) }
        #expect(try await c.login(target: "colab") == "lj")
        try await c.answer(job: "lj", value: "  4/0AbCode  \n")
        try await c.cancel(job: "lj")
        let reqs = s.requests
        #expect(reqs.map(\.url.path) == ["/api/targets/colab/login", "/api/jobs/lj/input", "/api/jobs/lj/cancel"])
        let body = try #require(try JSONSerialization.jsonObject(with: reqs[1].body) as? [String: Any])
        #expect(body["value"] as? String == "4/0AbCode")
    }

    // MARK: error mapping

    @Test func wrongTokenMapsToUnauthorized() async {
        let (_, c) = make { _ in .json(#"{"detail":"invalid or missing token"}"#, status: 401) }
        do { _ = try await c.dashboard(); Issue.record("expected failure") }
        catch let e as APIError { #expect(e.kind == .unauthorized && e.status == 401) }
        catch { Issue.record("unexpected \(error)") }
    }

    @Test func tooManyAttemptsAndBusyKeepDashboardMessage() async {
        let (_, c) = make { _ in .json(#"{"detail":"colab already has a running action"}"#, status: 409) }
        do { _ = try await c.restart(target: "colab"); Issue.record("expected failure") }
        catch let e as APIError { #expect(e.status == 409 && e.message == "colab already has a running action" && e.kind == .http) }
        catch { Issue.record("unexpected \(error)") }
        let (_, c2) = make { _ in .json(#"{"detail":"too many failed attempts; wait a few minutes"}"#, status: 429) }
        do { _ = try await c2.dashboard(); Issue.record("expected failure") }
        catch let e as APIError { #expect(e.status == 429 && e.message.contains("too many")) }
        catch { Issue.record("unexpected \(error)") }
    }

    @Test func offlineMapsToOffline() async {
        let (_, c) = make { _ in .failure(.cannotConnectToHost) }
        do { _ = try await c.quotas(); Issue.record("expected failure") }
        catch let e as APIError { #expect(e.kind == .offline(cloudflare: false)) }
        catch { Issue.record("unexpected \(error)") }
    }

    @Test func timeoutMapsToTimeout() async {
        let (_, c) = make { _ in .failure(.timedOut) }
        do { _ = try await c.checks(); Issue.record("expected failure") }
        catch let e as APIError { #expect(e.kind == .timeout) }
        catch { Issue.record("unexpected \(error)") }
    }

    @Test func notTheDashboardIsADecodingError() async {
        let (_, c) = make { _ in .html("<html>captive portal</html>", status: 200) }
        do { _ = try await c.dashboard(); Issue.record("expected failure") }
        catch let e as APIError { #expect(e.kind == .decoding) }
        catch { Issue.record("unexpected \(error)") }
    }

    // MARK: redaction

    @Test func tokenNeverAppearsInErrorsOrDescriptions() async {
        let (_, c) = make { _ in .json(#"{"detail":"nope"}"#, status: 401) }
        #expect(!c.description.contains(Self.token))
        #expect(!c.debugDescription.contains(Self.token))
        #expect(!"\(c)".contains(Self.token))
        #expect(!String(reflecting: c.baseURL).contains(Self.token))
        do { _ = try await c.dashboard() }
        catch let e as APIError {
            #expect(!e.message.contains(Self.token))
            #expect(!(e.errorDescription ?? "").contains(Self.token))
            #expect(!String(describing: e).contains(Self.token))
        } catch { Issue.record("unexpected \(error)") }
    }

    @Test func tokenIsNotPutInTheURL() async throws {
        let (s, c) = make { r in r.url.path.contains("/jobs/") ? .json(DashboardFixtures.jobFailed) : .json(DashboardFixtures.dashboard) }
        _ = try await c.dashboard(refresh: true)
        _ = try await c.job("x", since: 2)
        for r in s.requests { #expect(!r.url.absoluteString.contains(Self.token)) }
    }
}

@Suite("DashboardEndpoint")
struct DashboardEndpointTests {
    @Test func acceptsLANHttpAndBareHostPort() throws {
        #expect(try DashboardEndpoint.parse("http://192.168.1.140:8765").get().absoluteString == "http://192.168.1.140:8765")
        #expect(try DashboardEndpoint.parse(" 192.168.1.140:8765/ ").get().absoluteString == "http://192.168.1.140:8765")
        #expect(try DashboardEndpoint.parse("http://homeserver.local:8765/mobile?x=1").get().absoluteString == "http://homeserver.local:8765")
        #expect(try DashboardEndpoint.parse("http://10.0.0.5:8765").get().host == "10.0.0.5")
        #expect(try DashboardEndpoint.parse("http://localhost:8791").get().port == 8791)
    }

    @Test func refusesPlainHttpOffTheLAN() {
        for bad in ["http://example.com", "http://8.8.8.8:8765", "http://172.32.0.1", "http://dash.myhome.org:8765"] {
            #expect(DashboardEndpoint.parse(bad) == .failure(.plainHTTPOffLAN), "\(bad)")
        }
    }

    @Test func httpsIsAllowedAnywhere() throws {
        #expect(try DashboardEndpoint.parse("https://dash.example.com").get().scheme == "https")
    }

    @Test func rejectsGarbage() {
        for bad in ["", "   ", "ftp://x", "http://", "://"] {
            #expect(DashboardEndpoint.parse(bad) == .failure(.invalid), "\(bad)")
        }
    }

    @Test func stripsEmbeddedCredentials() throws {
        let u = try DashboardEndpoint.parse("http://user:pw@192.168.1.140:8765").get()
        #expect(u.user == nil && u.password == nil)
    }
}
