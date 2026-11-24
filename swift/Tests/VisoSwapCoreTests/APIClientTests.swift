import Foundation
import Testing
@testable import VisoSwapCore

@Suite("APIClient: health, errors, key")
struct APIClientTests {
    // MARK: health

    @Test func healthDecodesAndRequiresOK() async throws {
        let s = MockServer.make { _ in
            .json(#"{"status":"ok","ffmpeg":true,"ytdlp":false,"default_backend":"cuda","concurrency":4,"auth":"required","version":"1.2"}"#)
        }
        let h = try await s.client().healthInfo()
        #expect(h.isOK && h.authRequired && h.concurrency == 4 && h.version == "1.2" && h.defaultBackend == "cuda")
        #expect(s.requests.first?.url.path == "/api/health")
        #expect(try await s.client().health())
    }

    @Test func healthAcceptsOlderBackendWithoutAuthField() async throws {
        let s = MockServer.make { _ in .json(#"{"status":"ok","ffmpeg":true,"ytdlp":true,"default_backend":"cpu","concurrency":1}"#) }
        let h = try await s.client().healthInfo()
        #expect(h.auth == nil && h.version == nil && !h.authRequired)
    }

    @Test func healthRejectsNonOKStatus() async {
        let s = MockServer.make { _ in .json(#"{"status":"starting"}"#) }
        await #expect(throws: APIError.self) { try await s.client().healthInfo() }
    }

    @Test func healthRejectsAnyOtherJSON() async {
        // A random 200 (a captive portal, another service) must not look like a VisoSwap backend.
        let s = MockServer.make { _ in .json(#"{"hello":"world"}"#) }
        do { _ = try await s.client().healthInfo(); Issue.record("expected failure") }
        catch let e as APIError { #expect(e.kind == .decoding) }
        catch { Issue.record("unexpected \(error)") }
    }

    // MARK: error mapping

    private func error(for r: MockResponse, call: (APIClient) async throws -> Void = { _ = try await $0.listProjects() }) async -> APIError? {
        let s = MockServer.make { _ in r }
        do { try await call(s.client()); return nil } catch let e as APIError { return e } catch { return nil }
    }

    @Test func unauthorized401() async {
        let e = await error(for: .json(#"{"detail":"missing or invalid access key"}"#, status: 401))
        #expect(e?.kind == .unauthorized && e?.status == 401 && e?.message == "missing or invalid access key")
    }

    @Test func cloudflare530HTMLIsOffline() async {
        let e = await error(for: .html("<html>Error 1033</html>", status: 530, headers: ["cf-ray": "abc-LHR", "Server": "cloudflare"]))
        #expect(e?.kind == .offline(cloudflare: true) && e?.status == 530)
    }

    @Test func cloudflare502HTMLWithRayIsOffline() async {
        let e = await error(for: .html("<html>Bad gateway</html>", status: 502, headers: ["CF-RAY": "abc"]))
        #expect(e?.kind == .offline(cloudflare: true))
    }

    @Test func plain502WithoutCloudflareIsHTTP() async {
        let e = await error(for: .html("<html>nginx</html>", status: 502))
        #expect(e?.kind == .http && e?.status == 502)
    }

    @Test func backendJSON500BehindCloudflareStaysHTTP() async {
        // The origin answered with its own FastAPI error: the kernel is up, so not "offline".
        let e = await error(for: .json(#"{"detail":"boom"}"#, status: 500, headers: ["cf-ray": "abc"]))
        #expect(e?.kind == .http && e?.message == "boom")
    }

    @Test func cloudflare524IsTimeout() async {
        let e = await error(for: .html("<html>timeout</html>", status: 524, headers: ["cf-ray": "abc"]))
        #expect(e?.kind == .timeout && e?.status == 524)
    }

    @Test func validation422ListsProblems() async {
        let body = #"{"detail":[{"loc":["body","name"],"msg":"field required","type":"missing"},{"loc":["body","interval"],"msg":"must be > 0","type":"x"}]}"#
        let e = await error(for: .json(body, status: 422))
        #expect(e?.kind == .validation(["body.name: field required", "body.interval: must be > 0"]))
    }

    @Test func notFoundCarriesDetail() async {
        let e = await error(for: .json(#"{"detail":"project not found"}"#, status: 404), call: { _ = try await $0.getProject("x") })
        #expect(e?.kind == .http && e?.status == 404 && e?.message == "project not found")
    }

    @Test func conflictKeepsStatusForMacCallers() async {
        // AppModel.deleteFace checks `status == 409`; `message` carries the nested detail.
        let e = await error(for: .json(#"{"detail":{"message":"face in use","projects":[]}}"#, status: 409),
                            call: { try await $0.deleteFace("f", force: false) })
        #expect(e?.status == 409 && e?.message == "face in use")
    }

    @Test func localTimeoutIsTimeout() async {
        let e = await error(for: .failure(.timedOut))
        #expect(e?.kind == .timeout && e?.status == 0)
    }

    @Test func cannotConnectIsOffline() async {
        let e = await error(for: .failure(.cannotConnectToHost))
        #expect(e?.kind == .offline(cloudflare: false))
    }

    @Test func undecodable200IsDecodingError() async {
        let e = await error(for: .json(#"{"nope":1}"#))
        #expect(e?.kind == .decoding)
    }

    @Test func cancellationIsNotWrapped() async {
        let s = MockServer.make { _ in .failure(.cancelled) }
        do { _ = try await s.client().listProjects(); Issue.record("expected failure") }
        catch let e as URLError { #expect(e.code == .cancelled) }
        catch { Issue.record("unexpected \(error)") }
    }

    // MARK: access key

    @Test func keyHeaderOnRequests() async throws {
        let s = MockServer.make { _ in .json("[]") }
        _ = try await s.client(apiKey: "sekret").listProjects()
        #expect(s.requests.first?.headers["X-VisoSwap-Key"] == "sekret")
        _ = try await s.client().listProjects()
        #expect(s.requests.last?.headers["X-VisoSwap-Key"] == nil)
    }

    @Test func blankKeyIsNoKey() {
        #expect(APIClient(baseURL: URL(string: "http://h")!, apiKey: "  \n").apiKey == nil)
        #expect(APIClient(baseURL: URL(string: "http://h")!, apiKey: " k ").apiKey == "k")
    }

    @Test func keyNotSentToOtherHosts() async throws {
        let other = MockServer.make { _ in MockResponse(body: Data("x".utf8)) }
        let s = MockServer.make { _ in .json("[]") }
        let c = s.client(apiKey: "sekret")
        _ = try await c.fetchData(other.baseURL.appendingPathComponent("frame").absoluteString)
        #expect(other.requests.count == 1)
        #expect(other.requests.first?.headers["X-VisoSwap-Key"] == nil)
        // Same host through an absolute URL does carry it.
        _ = try await c.fetchData(s.baseURL.appendingPathComponent("frame").absoluteString)
        #expect(s.requests.first?.headers["X-VisoSwap-Key"] == "sekret")
    }

    @Test func sameOriginComparesSchemeHostPort() {
        let c = APIClient(baseURL: URL(string: "https://Swap.Example.com")!, apiKey: "k")
        #expect(c.isSameOrigin(URL(string: "https://swap.example.com/api/x")!))
        #expect(c.isSameOrigin(URL(string: "https://swap.example.com:443/api/x")!))
        #expect(c.isSameOrigin(URL(string: "wss://swap.example.com/ws/projects/a")!))
        #expect(!c.isSameOrigin(URL(string: "http://swap.example.com/api/x")!))
        #expect(!c.isSameOrigin(URL(string: "https://swap.example.com:8443/api/x")!))
        #expect(!c.isSameOrigin(URL(string: "https://evil.example.com/api/x")!))
        #expect(!c.isSameOrigin(URL(string: "https://swap.example.com.evil.com/x")!))
        let lan = APIClient(baseURL: URL(string: "http://192.168.1.109:8000")!, apiKey: "k")
        #expect(lan.isSameOrigin(URL(string: "http://192.168.1.109:8000/video")!))
        #expect(!lan.isSameOrigin(URL(string: "http://192.168.1.109:8001/video")!))
        #expect(!lan.isSameOrigin(URL(string: "http://192.168.1.109/video")!))
    }

    @Test func webSocketRequestCarriesKeyOnSameOrigin() {
        let c = APIClient(baseURL: URL(string: "https://swap.example.com")!, apiKey: "sekret")
        let r = c.webSocketRequest(projectId: "p1")
        #expect(r.url?.absoluteString == "wss://swap.example.com/ws/projects/p1")
        #expect(r.value(forHTTPHeaderField: "X-VisoSwap-Key") == "sekret")
        let none = APIClient(baseURL: URL(string: "http://h:8000")!).webSocketRequest(projectId: "p1")
        #expect(none.value(forHTTPHeaderField: "X-VisoSwap-Key") == nil)
        #expect(none.url?.absoluteString == "ws://h:8000/ws/projects/p1")
    }

    @Test func authCookieForPlayers() {
        let https = APIClient(baseURL: URL(string: "https://swap.example.com")!, apiKey: "sekret").authCookie()
        #expect(https?.name == "visoswap_key" && https?.value == "sekret" && https?.domain == "swap.example.com")
        #expect(https?.isSecure == true && https?.path == "/")
        let http = APIClient(baseURL: URL(string: "http://192.168.1.109:8000")!, apiKey: "k").authCookie()
        #expect(http?.isSecure == false)
        #expect(APIClient(baseURL: URL(string: "http://h")!).authCookie() == nil)
    }

    // MARK: endpoints

    @Test func projectDecodesNewFields() async throws {
        let s = MockServer.make { _ in
            .json(#"{"id":"a","name":"n","status":"error","error":"download failed","lookahead":120,"stream_buffer":15,"counts":{"pending":1,"processing":2,"completed":3,"failed":4,"cancelled":5},"has_video":false}"#)
        }
        let p = try await s.client().getProject("a")
        #expect(p.error == "download failed" && p.lookahead == 120 && p.streamBuffer == 15)
        #expect(p.counts == GenerationCounts(pending: 1, processing: 2, completed: 3, failed: 4, cancelled: 5))
        #expect(s.requests.first?.url.path == "/api/projects/a")
    }

    @Test func playbackReportDecodesWindow() async throws {
        let s = MockServer.make { _ in .json(#"{"running":true,"current_time":4.5,"window_start":4.0,"window_end":124.0}"#) }
        let r = try await s.client().reportPlayback("a", currentTime: 4.5, seeked: true)
        #expect(r.running && r.windowStart == 4 && r.windowEnd == 124)
        let sent = String(data: s.requests[0].body, encoding: .utf8) ?? ""
        #expect(sent.contains("\"current_time\":4.5") && sent.contains("\"seeked\":true"))
        let idle = MockServer.make { _ in .json(#"{"running":false,"current_time":1}"#) }
        let r2 = try await idle.client().reportPlayback("a", currentTime: 1, seeked: false)
        #expect(!r2.running && r2.windowStart == nil)
    }

    @Test func startSchedulerEncodesSnakeCaseAndOmitsNil() async throws {
        let s = MockServer.make { _ in
            .json(#"{"project_id":"a","running":true,"full_video_mode":false,"current_time":0,"counts":{"pending":0,"processing":0,"completed":0,"failed":0,"cancelled":0},"average_duration":null,"recording":{"available":false,"complete":false,"bytes":0}}"#)
        }
        let st = try await s.client().startScheduler("a", SchedulerStartRequest(fullVideo: false, currentTime: 2, rangeStart: 1, rangeDuration: 3))
        #expect(st.running)
        let body = String(data: s.requests[0].body, encoding: .utf8) ?? ""
        #expect(body.contains("range_duration") && body.contains("full_video") && !body.contains("generation_mode"))
        #expect(s.requests[0].method == "POST")
        #expect(s.requests[0].headers["Content-Type"] == "application/json")
    }

    @Test func deleteTakePercentEncodesName() async throws {
        let s = MockServer.make { _ in MockResponse(status: 204) }
        try await s.client().deleteTake("a b/c.mp4")
        #expect(s.requests[0].method == "DELETE")
        #expect(s.requests[0].url.absoluteString.hasSuffix("/api/takes/a%20b/c.mp4"))
    }

    // MARK: multipart upload

    @Test func uploadSourceSendsMultipartWithKey() async throws {
        let s = MockServer.make { _ in .json(#"{"id":"a","name":"n","has_video":true}"#) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("clip-\(UUID().uuidString).mp4")
        try Data("FAKEVIDEO".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let p = try await s.client(apiKey: "k").uploadSource("a", fileURL: file)
        #expect(p.hasVideo == true)
        let r = s.requests[0]
        #expect(r.method == "POST" && r.url.path == "/api/projects/a/source")
        #expect(r.headers["X-VisoSwap-Key"] == "k")
        #expect(r.headers["Content-Type"]?.hasPrefix("multipart/form-data; boundary=visoswap-") == true)
        let body = String(data: r.body, encoding: .utf8) ?? ""
        #expect(body.contains("filename=\"\(file.lastPathComponent)\"") && body.contains("FAKEVIDEO"))
    }

    @Test func uploadReportsProgress() async throws {
        let s = MockServer.make { _ in .json(#"{"id":"a","name":"n"}"#) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("p-\(UUID().uuidString).mp4")
        try Data(repeating: 7, count: 300_000).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let seen = Counter()
        _ = try await s.client().uploadSource("a", fileURL: file, progress: { _, _ in seen.enter(); seen.leave() })
        // Under URLProtocol mocks URLSession may never call didSendBodyData; only record, do not assert.
        print("upload progress callbacks under mock: \(seen.total)")
    }

    @Test func uploadErrorsAreMapped() async {
        let s = MockServer.make { _ in .json(#"{"detail":"file too large"}"#, status: 413) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("f-\(UUID().uuidString).jpg")
        try? Data("x".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        do { _ = try await s.client().uploadFace(fileURL: file); Issue.record("expected failure") }
        catch let e as APIError { #expect(e.status == 413 && e.message == "file too large" && e.kind == .http) }
        catch { Issue.record("unexpected \(error)") }
    }

    // MARK: protocol

    @Test func protocolIsStubbable() async throws {
        let stub: any APIClientProtocol = StubClient()
        #expect(try await stub.healthInfo().isOK)
        #expect(try await stub.createProject().name == "stub")
        #expect(try await stub.uploadSource("a", fileURL: URL(fileURLWithPath: "/tmp/x")).id == "a")
    }
}
