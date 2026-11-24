import Foundation
import Photos
import Testing
@testable import VisoSwapCore
@testable import VisoSwapiOS

@MainActor
private func makeStore(keyStore: any KeyStoring = MemoryKeyStore(), api: StubAPI = StubAPI()) -> BackendStore {
    BackendStore(keyStore: keyStore, persistence: MemoryStatePersistence(), clientFactory: { url, key in
        var a = api
        a.baseURL = url
        a.apiKey = key
        return BackendClients(api: a, frames: a)
    })
}

@MainActor
struct BackendStoreTests {
    @Test func presetsExistAndKeyRoundTrips() {
        let store = makeStore()
        #expect(store.profiles.count >= 4)
        let id = store.profiles[0].id
        #expect(store.setKey("  secret-1  ", for: id))
        #expect(store.key(for: id) == "secret-1")
        store.setKey("", for: id)
        #expect(store.key(for: id) == nil)
    }

    @Test func refusedKeychainKeepsKeyInMemoryOnlyByDefault() {
        let persistence = MemoryStatePersistence()
        let store = BackendStore(keyStore: MemoryKeyStore(failing: true), persistence: persistence,
                                 clientFactory: { _, _ in BackendClients(api: StubAPI(), frames: StubAPI()) })
        let id = store.profiles[0].id
        #expect(store.setKey("secret-2", for: id) == false)
        #expect(store.key(for: id) == "secret-2")
        #expect(store.keyStorageNote != nil)
        #expect(persistence.load()?.fileKeys.isEmpty == true)
        store.setKey("", for: id)
        #expect(store.keyStorageNote == nil)
    }

    @Test func plaintextFallbackIsOptInAndReversible() {
        let persistence = MemoryStatePersistence()
        let store = BackendStore(keyStore: MemoryKeyStore(failing: true), persistence: persistence,
                                 clientFactory: { _, _ in BackendClients(api: StubAPI(), frames: StubAPI()) })
        let id = store.profiles[0].id
        store.setKey("secret-3", for: id)
        store.setAllowPlaintextKeys(true)
        #expect(persistence.load()?.fileKeys.values.contains("secret-3") == true)
        #expect(store.key(for: id) == "secret-3")
        store.setAllowPlaintextKeys(false)
        #expect(persistence.load()?.fileKeys.isEmpty == true)
        #expect(store.key(for: id) == "secret-3")
    }

    @Test func legacyPlaintextKeysMoveToKeychainAndAreScrubbed() {
        var state = PersistedState()
        state.profiles = BackendProfile.presets()
        let id = state.profiles[0].id
        state.fileKeys[id.uuidString] = "legacy-key"
        let persistence = MemoryStatePersistence(state)
        let keychain = MemoryKeyStore()
        let store = BackendStore(keyStore: keychain, persistence: persistence,
                                 clientFactory: { _, _ in BackendClients(api: StubAPI(), frames: StubAPI()) })
        #expect(keychain.key(for: id) == "legacy-key")
        #expect(store.key(for: id) == "legacy-key")
        #expect(persistence.load()?.fileKeys.isEmpty == true)
    }

    @Test func legacyPlaintextKeysStayOutOfFileWhenKeychainRefuses() {
        var state = PersistedState()
        state.profiles = BackendProfile.presets()
        let id = state.profiles[0].id
        state.fileKeys[id.uuidString] = "legacy-key"
        let persistence = MemoryStatePersistence(state)
        let store = BackendStore(keyStore: MemoryKeyStore(failing: true), persistence: persistence,
                                 clientFactory: { _, _ in BackendClients(api: StubAPI(), frames: StubAPI()) })
        #expect(store.key(for: id) == "legacy-key")
        #expect(persistence.load()?.fileKeys.isEmpty == true)
    }

    @Test func oldStateFileWithoutNewFieldStillLoads() throws {
        let json = #"{"profiles":[],"lastProject":{},"fileKeys":{}}"#
        let state = try JSONDecoder().decode(PersistedState.self, from: Data(json.utf8))
        #expect(state.allowPlaintextKeys == false)
    }

    @Test func removingProfileDropsItsKey() {
        let store = makeStore()
        let id = store.profiles[0].id
        store.setKey("k", for: id)
        store.remove(id)
        #expect(store.key(for: id) == nil)
        #expect(store.profile(id) == nil)
    }
}

@MainActor
struct SessionModelTests {
    @Test func connectLoadsProjectsAndSelectsFirst() async {
        var api = StubAPI()
        api.projects = .success([StubAPI.project("p1"), StubAPI.project("p2")])
        let session = SessionModel(store: makeStore(api: api), socketFactory: { _, _ in FakeSocket() })
        await session.connect()
        #expect(session.projects.count == 2)
        #expect(session.selectedProjectID == "p1")
        session.studio?.close()
    }

    @Test func switchingBackendBumpsEpoch() async {
        var api = StubAPI()
        api.projects = .success([StubAPI.project("p1")])
        let store = makeStore(api: api)
        let session = SessionModel(store: store, socketFactory: { _, _ in FakeSocket() })
        await session.connect(to: store.profiles[0])
        let first = session.epoch
        await session.connect(to: store.profiles[1])
        #expect(session.epoch > first)
        #expect(session.backend?.id == store.profiles[1].id)
        session.studio?.close()
    }

    @Test func unauthorizedListShowsBanner() async {
        var api = StubAPI()
        api.projects = .failure(APIError(status: 401, message: "no", kind: .unauthorized))
        let session = SessionModel(store: makeStore(api: api), socketFactory: { _, _ in FakeSocket() })
        await session.connect()
        #expect(session.banner != nil)
        #expect(session.projects.isEmpty)
    }
}

@MainActor
struct NewProjectModelTests {
    private func model(url: String = "https://swap.basic.int.eu.org") async -> NewProjectModel {
        let store = makeStore()
        let profile = BackendProfile(name: "T", urlString: url, kind: .custom)
        store.add(profile)
        store.selectedID = profile.id
        let session = SessionModel(store: store, socketFactory: { _, _ in FakeSocket() })
        await session.connect(to: profile)
        return NewProjectModel(session: session, transfers: TransferModel(grace: NoBackgroundGrace()))
    }

    private func video(seconds: Double, bytes: Int64 = 50_000_000) -> VideoInfo {
        VideoInfo(fileURL: URL(filePath: "/tmp/x.mov"), displayName: "x.mov", duration: seconds, width: 1920, height: 1080,
                  bytes: bytes, codec: "H.264", frameRate: 30, isHDR: false, hasAudio: true)
    }

    @Test func blockerWalksThroughRequirements() async {
        let m = await model()
        #expect(m.blocker == "Pick a video or paste a URL.")
        m.setVideo(video(seconds: 60))
        #expect(m.blocker == "Pick a source face.")
        #expect(!m.canStart)
    }

    @Test func longVideoNeedsTrimAndTrimToFitFixesIt() async {
        let m = await model()
        m.setVideo(video(seconds: 3600, bytes: 3_000_000_000))
        #expect(m.needsTrim)
        #expect(!m.fits(.p480))
        m.trimToFit()
        #expect(m.isTrimmed)
        #expect(m.estimate(for: m.quality) <= UploadEstimate.tunnelCapBytes)
    }

    @Test func lanBackendHasNoCap() async {
        let m = await model(url: "http://192.168.1.50:8000")
        m.setVideo(video(seconds: 3600, bytes: 3_000_000_000))
        #expect(m.cap == nil)
        #expect(!m.needsTrim)
        #expect(m.fits(.original))
    }

    @Test func transcodeLargerThanSourceIsNotOffered() async {
        let m = await model()
        m.setVideo(video(seconds: 61, bytes: 2_500_000))
        #expect(m.offeredQualities == [.original])
        #expect(m.quality == .original)
        m.setVideo(video(seconds: 61, bytes: 80_000_000))
        #expect(m.offeredQualities.contains(.p720))
    }

    @Test func overCapSourceStillOffersTranscodes() async {
        let m = await model()
        m.setVideo(video(seconds: 300, bytes: 400_000_000))
        #expect(m.isOffered(.p480))
        #expect(m.quality != .original)
    }

    @Test func shortClipKeepsBackendQuality() async {
        let m = await model()
        m.setVideo(video(seconds: 30))
        #expect(m.quality == .p720)
        #expect(m.fits(.p720))
    }
}

@MainActor
struct ResultsModelTests {
    @Test func staleSignatureIsIgnored() {
        let session = SessionModel(store: makeStore(), socketFactory: { _, _ in FakeSocket() })
        let results = ResultsModel(session: session, transfers: TransferModel(grace: NoBackgroundGrace()))
        #expect(results.local("recording:a", matching: "1-true") == nil)
        let a = ResultsModel.signature(RecordingInfo(available: true, complete: true, bytes: 10))
        let b = ResultsModel.signature(RecordingInfo(available: true, complete: false, bytes: 10))
        #expect(a != b)
    }
}

@MainActor
struct SaveToPhotosTests {
    private func make(_ access: PhotosAccess, saved: SavedBox = SavedBox()) -> (ResultsModel, SavedBox) {
        let session = SessionModel(store: makeStore(), socketFactory: { _, _ in FakeSocket() })
        let results = ResultsModel(session: session, transfers: TransferModel(grace: NoBackgroundGrace()))
        results.registerLocal("recording:a", file: URL(filePath: "/tmp/a.mp4"), signature: "1-true")
        results.requestPhotosAccess = { access }
        results.addVideoToPhotos = { _ in saved.count += 1 }
        return (results, saved)
    }

    final class SavedBox: @unchecked Sendable { var count = 0 }

    @Test func deniedShowsBannerWithSettingsLinkAndDoesNotSave() async {
        let (r, saved) = make(.denied)
        await r.saveToPhotos("recording:a")
        #expect(r.photosProblem == .denied && r.photosProblem?.canOpenSettings == true && r.photosProblem?.message != nil)
        #expect(saved.count == 0 && !r.savedToPhotos.contains("recording:a"))
    }

    @Test func restrictedExplainsWithoutASettingsLink() async {
        let (r, saved) = make(.restricted)
        await r.saveToPhotos("recording:a")
        #expect(r.photosProblem == .restricted && r.photosProblem?.canOpenSettings == false && saved.count == 0)
    }

    @Test func limitedStillSavesAndClearsEarlierProblem() async {
        let (r, saved) = make(.denied)
        await r.saveToPhotos("recording:a")
        r.requestPhotosAccess = { .limited }
        await r.saveToPhotos("recording:a")
        #expect(r.photosProblem == nil && saved.count == 1 && r.savedToPhotos.contains("recording:a"))
    }

    @Test func systemStatusesMapToAccess() {
        #expect(PhotosAccess(.authorized) == .granted && PhotosAccess(.limited) == .limited)
        #expect(PhotosAccess(.denied) == .denied && PhotosAccess(.notDetermined) == .denied && PhotosAccess(.restricted) == .restricted)
    }
}

@MainActor
struct AppEnvironmentTests {
    @Test func hostedAppIsInertUnderTests() {
        #expect(AppEnvironment.isTesting)
    }
}
