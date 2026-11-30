import Foundation
import Testing
@testable import VisoSwapCore
@testable import VisoSwapiOS

private final class StubDashboard: DashboardAPI, @unchecked Sendable {
    private let lock = NSLock()
    var snapshotJSON = #"{"targets":{"kaggle":{"state":"healthy","healthy":true,"url":"https://swap.basic.int.eu.org"},"colab":{"state":"down","url":"https://colab.example.org"}}}"#
    var error: Error?
    var quotasPending = false
    var checksFail = false
    var jobPolls: [String] = []
    private(set) var calls: [String] = []
    private(set) var tokens: [String] = []
    private var jobCount = 0

    func record(_ s: String) { lock.withLock { calls.append(s) } }
    private func decode<T: Decodable>(_ json: String) -> T {
        let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase
        return try! d.decode(T.self, from: Data(json.utf8))
    }
    func dashboard(refresh: Bool) async throws -> DashboardSnapshot { record("dashboard"); if let error { throw error }; return decode(snapshotJSON) }
    func quotas(refresh: Bool) async throws -> QuotaSnapshot { record("quotas"); return decode(quotasPending ? #"{"kaggle":{"available":true},"pending":true}"# : #"{"kaggle":{"available":true,"gpu":{"remaining":18.9,"total":30}},"pending":false}"#) }
    func checks(refresh: Bool) async throws -> ChecksSnapshot { record("checks"); if checksFail { throw URLError(.timedOut) }; return decode(#"{"targets":{"colab":{"checks":[{"id":"colab.login","service":"colab login","state":"invalid"}]}}}"#) }
    func logs(target: String, source: String, lines: Int) async throws -> DashboardLogTail { record("logs"); return decode(#"{"ok":true,"lines":["a"]}"#) }
    func job(_ id: String, since: Int) async throws -> DashboardJob {
        record("job:\(since)")
        let n = lock.withLock { () -> Int in let v = jobCount; jobCount += 1; return v }
        if n == 0 { return decode(#"{"id":"j1","state":"running","lines":["step 1","step 2"],"next":2}"#) }
        return decode(#"{"id":"j1","state":"done","lines":["step 3"],"next":3,"result":{"ok":true}}"#)
    }
    func start(target: String, options: DashboardStartOptions) async throws -> String { record("start:\(target)"); if let error { throw error }; return "j1" }
    func restart(target: String, options: DashboardStartOptions) async throws -> String { record("restart:\(target)"); return "j1" }
    func stop(target: String) async throws -> String { record("stop:\(target)"); return "j1" }
    func provision(target: String) async throws -> String { record("provision:\(target)"); if let error { throw error }; return "j1" }
    func login(target: String) async throws -> String { record("login:\(target)"); return "j1" }
    func answer(job: String, value: String) async throws { record("answer") }
    func cancel(job: String) async throws { record("cancel") }
}

@MainActor
private func makeModel(token: String? = "tok-ABCDEFGH", keys: MemoryKeyStore = MemoryKeyStore(), stub: StubDashboard = StubDashboard(),
                       suite: String = UUID().uuidString) -> (LauncherModel, StubDashboard, UserDefaults) {
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    if let token { try? keys.setKey(token, for: LauncherModel.tokenAccount) }
    let model = LauncherModel(keyStore: keys, defaults: defaults, factory: { _, _ in stub })
    return (model, stub, defaults)
}

@MainActor
private func makeStore() -> BackendStore {
    BackendStore(keyStore: MemoryKeyStore(), persistence: MemoryStatePersistence(),
                 clientFactory: { _, _ in BackendClients(api: StubAPI(), frames: StubAPI()) })
}

@MainActor
struct LauncherModelTests {
    @Test func withoutTokenNothingIsRequestedAndBannerSaysSo() async {
        let (m, stub, _) = makeModel(token: nil)
        await m.refresh()
        #expect(m.problem == .notConfigured && stub.calls.isEmpty)
    }

    @Test func refreshFillsCardsQuotasAndLogins() async {
        let (m, _, _) = makeModel()
        await m.refresh()
        #expect(m.problem == nil)
        #expect(m.snapshot?.targets["kaggle"]?.healthy == true)
        #expect(m.quotas?.quotas["kaggle"]?.gpu?.remaining == 18.9)
        #expect(m.checks?.targets["colab"]?.checks.first?.isOK == false)
    }

    @Test func wrongTokenAndOfflineMapToBanners() async {
        let stub = StubDashboard()
        stub.error = APIError(status: 401, message: "x", kind: .unauthorized)
        let (m, _, _) = makeModel(stub: stub)
        await m.refresh()
        #expect(m.problem == .wrongToken)
        stub.error = URLError(.cannotConnectToHost)
        await m.refresh()
        guard case .unreachable = m.problem else { Issue.record("expected unreachable, got \(String(describing: m.problem))"); return }
    }

    @Test func pollingStopsAfterWrongTokenUntilANewTokenIsSaved() async {
        let stub = StubDashboard()
        stub.error = APIError(status: 401, message: "x", kind: .unauthorized)
        let (m, _, _) = makeModel(stub: stub)
        await m.pollOnce()
        await m.pollOnce()
        await m.pollOnce()
        #expect(m.problem == .wrongToken)
        #expect(stub.calls.filter { $0 == "dashboard" }.count == 1)
        stub.error = nil
        m.saveToken("tok-NEWNEWNEW")
        await m.pollOnce()
        #expect(m.problem == nil && m.snapshot != nil)
    }

    @Test func rateLimitPausesPolling() async {
        let stub = StubDashboard()
        stub.error = APIError(status: 429, message: "slow down", kind: .http)
        let (m, _, _) = makeModel(stub: stub)
        await m.pollOnce()
        await m.pollOnce()
        #expect(stub.calls.filter { $0 == "dashboard" }.count == 1)
    }

    @Test func pendingQuotasAreRetriedOnTheNextPassButSettledOnesWait() async {
        let stub = StubDashboard()
        stub.quotasPending = true
        let (m, _, _) = makeModel(stub: stub)
        await m.refresh()
        await m.pollOnce()
        #expect(stub.calls.filter { $0 == "quotas" }.count == 2, "pending quotas are asked again straight away")
        stub.quotasPending = false
        await m.pollOnce()
        await m.pollOnce()
        #expect(stub.calls.filter { $0 == "quotas" }.count == 3, "once settled, the 30 s slow refresh applies")
    }

    @Test func aFailedSlowReadIsNotRetriedEveryPass() async {
        let stub = StubDashboard()
        stub.checksFail = true
        let (m, _, _) = makeModel(stub: stub)
        await m.refresh()
        await m.pollOnce()
        await m.pollOnce()
        #expect(stub.calls.filter { $0 == "checks" }.count == 1)
        #expect(m.snapshot != nil && m.quotas != nil && m.checks == nil && m.problem == nil)
    }

    @Test func plainHTTPOffTheLANIsRefusedAndAddressPersists() {
        let (m, _, defaults) = makeModel()
        #expect(m.saveEndpoint("http://example.com:8765") == .plainHTTPOffLAN)
        #expect(m.endpointText == LauncherModel.defaultURL)
        #expect(m.saveEndpoint("192.168.1.50:8765") == nil)
        #expect(m.endpointText == "http://192.168.1.50:8765")
        #expect(defaults.string(forKey: "launcher.dashboardURL") == "http://192.168.1.50:8765")
    }

    @Test func tokenGoesToKeychainNotDefaultsAndRefusedKeychainKeepsItInMemory() {
        let keys = MemoryKeyStore()
        let (m, _, defaults) = makeModel(token: nil, keys: keys)
        m.saveToken("  tok-ZZZZZZZZ  ")
        #expect(keys.key(for: LauncherModel.tokenAccount) == "tok-ZZZZZZZZ")
        #expect(!defaults.dictionaryRepresentation().values.contains { "\($0)".contains("tok-ZZZZZZZZ") })

        let refusing = MemoryKeyStore(failing: true)
        let (m2, _, _) = makeModel(token: nil, keys: refusing)
        m2.saveToken("tok-YYYYYYYY")
        #expect(m2.hasToken && m2.tokenStorageNote != nil)
        #expect(refusing.key(for: LauncherModel.tokenAccount) == nil)
    }

    @Test func savingAnEmptyTokenRemovesIt() {
        let keys = MemoryKeyStore()
        let (m, _, _) = makeModel(keys: keys)
        #expect(m.hasToken)
        m.saveToken("")
        #expect(!m.hasToken && keys.key(for: LauncherModel.tokenAccount) == nil && m.problem == .notConfigured)
    }

    @Test func tokenIsMaskedInTheAppLog() {
        let (m, _, _) = makeModel(token: nil, keys: MemoryKeyStore(failing: true))
        m.saveToken("tok-LOGCHECK-123456")
        AppLog.shared.log("request failed for tok-LOGCHECK-123456")
        #expect(!AppLog.shared.snapshot().contains { $0.text.contains("tok-LOGCHECK-123456") })
    }

    @Test func startTracksJobLinesAndRefreshesWhenDone() async {
        let (m, stub, _) = makeModel()
        await m.refresh()
        await m.start("colab", options: .init(gpu: "T4"))
        #expect(stub.calls.contains("start:colab"))
        #expect(m.jobs["colab"]?.state == "running" && m.jobs["colab"]?.lines == ["step 1", "step 2"])
        #expect(m.hasActiveJob)
        await m.pollOnce()
        #expect(m.jobs["colab"]?.isFinished == true && m.jobs["colab"]?.lines.last == "step 3" && m.jobs["colab"]?.ok == true)
        #expect(!m.hasActiveJob)
        #expect(stub.calls.contains("job:2"))
    }

    @Test func provisionHoldsAGpuAsAJob() async {
        let (m, stub, _) = makeModel()
        await m.refresh()
        await m.provision("colab")
        #expect(stub.calls.contains("provision:colab"))
        #expect(m.jobs["colab"]?.action == "provision")      // the card follows it like start/restart
        await m.pollOnce()
        #expect(m.jobs["colab"]?.isFinished == true)
    }

    @Test func provisionErrorLandsOnTheCard() async {
        let stub = StubDashboard()
        let (m, _, _) = makeModel(stub: stub)
        await m.refresh()
        stub.error = APIError(status: 400, message: "provision takes no options", kind: .http)
        await m.provision("colab")
        #expect(m.actionErrors["colab"] == "provision takes no options")
    }

    @Test func busyConflictShowsOnTheCardNotAsABanner() async {
        let stub = StubDashboard()
        let (m, _, _) = makeModel(stub: stub)
        await m.refresh()
        stub.error = APIError(status: 409, message: "colab already has a running action", kind: .http)
        await m.start("colab", options: .init())
        #expect(m.actionErrors["colab"] == "colab already has a running action")
    }

    @Test func unknownTargetIsIgnored() async {
        let (m, stub, _) = makeModel()
        await m.stop("../x")
        #expect(stub.calls.isEmpty)
    }

    @Test func useAsBackendAddsOnceAndSelects() async {
        let (m, _, _) = makeModel()
        await m.refresh()
        let store = makeStore()
        let before = store.profiles.count
        let id = m.useAsBackend("kaggle", in: store)
        #expect(id != nil && store.selectedID == id)
        #expect(store.profiles.count == before, "the Kaggle preset has the same URL, so it is selected, not duplicated")
        let colab = m.useAsBackend("colab", in: store)
        #expect(colab != nil && store.profiles.count == before + 1 && store.selected?.kind == .colab)
        _ = m.useAsBackend("colab", in: store)
        #expect(store.profiles.count == before + 1)
    }

    @Test func downTargetWithoutURLCannotBeUsed() async {
        let stub = StubDashboard()
        stub.snapshotJSON = #"{"targets":{"colab":{"state":"down"}}}"#
        let (m, _, _) = makeModel(stub: stub)
        await m.refresh()
        #expect(m.useAsBackend("colab", in: makeStore()) == nil)
    }
}
