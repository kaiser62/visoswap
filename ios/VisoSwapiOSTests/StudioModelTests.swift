import Foundation
import Testing
import VisoSwapCore
@testable import VisoSwapiOS

/// Socket double: records handlers so a test can push events and states.
final class FakeSocket: ProjectSocketing, @unchecked Sendable {
    nonisolated(unsafe) static var last: (FakeSocket, SocketHandlers)?
    private(set) var started = false
    private(set) var stopped = false
    func start() { started = true }
    func stop() { stopped = true }
}

@MainActor
struct StudioModelTests {
    private func make(_ api: StubAPI, banners: BannerBox = BannerBox(), poll: Duration = .seconds(3600)) -> StudioModel {
        let factory: SocketFactory = { _, handlers in
            let s = FakeSocket()
            FakeSocket.last = (s, handlers)
            return s
        }
        return StudioModel(projectID: "a", project: nil, api: api, socketFactory: factory,
                           pollInterval: poll, report: { banners.items.append($0) })
    }

    @Test func activateLoadsStatusAndCounts() async {
        var api = StubAPI()
        api.statusResult = .success(StubAPI.status(running: true, counts: GenerationCounts(pending: 2, processing: 1, completed: 7, failed: 0, cancelled: 0)))
        let studio = make(api)
        await studio.activate()
        #expect(studio.running)
        #expect(studio.counts.completed == 7)
        #expect(studio.coverage == 0.7)
        studio.close()
    }

    @Test func liveRunStopsWhenPlaybackEndsAndQueueIsEmpty() async {
        var api = StubAPI()
        api.statusResult = .success(StubAPI.status(running: false, counts: GenerationCounts(pending: 0, processing: 0, completed: 9, failed: 0, cancelled: 0)))
        let studio = make(api)
        studio.handle(.hello(running: true, counts: GenerationCounts(pending: 0, processing: 0, completed: 9, failed: 0, cancelled: 0)))
        #expect(studio.running)
        await studio.playbackEnded()
        #expect(!studio.running)
        studio.close()
    }

    @Test func liveRunWaitsForInFlightFramesAfterPlaybackEnds() async {
        var api = StubAPI()
        api.statusResult = .success(StubAPI.status(running: false, counts: GenerationCounts(pending: 0, processing: 0, completed: 10, failed: 0, cancelled: 0)))
        let studio = make(api)
        studio.handle(.hello(running: true, counts: GenerationCounts(pending: 0, processing: 2, completed: 8, failed: 0, cancelled: 0)))
        await studio.playbackEnded()
        #expect(studio.running, "frames still processing")
        studio.handle(.queueUpdated(GenerationCounts(pending: 0, processing: 0, completed: 10, failed: 0, cancelled: 0)))
        try? await Task.sleep(for: .milliseconds(200))
        #expect(!studio.running)
        studio.close()
    }

    @Test func exportRunIsNotStoppedByPlaybackEnd() async {
        let studio = make(StubAPI())
        studio.mode = .export
        studio.handle(.hello(running: true, counts: GenerationCounts(pending: 0, processing: 0, completed: 1, failed: 0, cancelled: 0)))
        await studio.playbackEnded()
        #expect(studio.running)
        studio.close()
    }

    @Test func completedEventUpdatesIndexAndRanges() {
        let studio = make(StubAPI())
        studio.handle(.generationCompleted(timestamp: 1.0, path: "/f1", duration: 0.1))
        studio.handle(.generationCompleted(timestamp: 1.04, path: "/f2", duration: 0.1))
        #expect(studio.index.count == 2)
        #expect(!studio.generatedRanges.isEmpty)
        #expect(studio.indexRevision == 2)
        studio.close()
    }

    @Test func rejected401ReportsKeyBanner() async {
        var api = StubAPI()
        api.projectResult = .failure(APIError(status: 401, message: "no", kind: .unauthorized))
        let box = BannerBox()
        let studio = make(api, banners: box)
        studio.socketStateChanged(.rejected(status: 401))
        try? await Task.sleep(for: .milliseconds(200))
        #expect(box.items.count == 1)
        studio.close()
    }

    @Test func rejected404MarksProjectGone() async {
        var api = StubAPI()
        api.projectResult = .failure(APIError(status: 404, message: "gone"))
        let studio = make(api)
        studio.socketStateChanged(.rejected(status: 404))
        try? await Task.sleep(for: .milliseconds(200))
        #expect(studio.projectGone)
        studio.close()
    }

    @Test func startTimeoutRereadsStatusBeforeFailing() async {
        var api = StubAPI()
        api.startResult = .failure(APIError(status: 524, message: "timeout", kind: .timeout))
        api.statusResult = .success(StubAPI.status(running: true))
        let box = BannerBox()
        let studio = make(api, banners: box)
        await studio.startRun()
        #expect(studio.running)
        #expect(box.items.isEmpty)
        studio.close()
    }

    @Test func disconnectedSocketFallsBackToPolling() async {
        var api = StubAPI()
        api.statusResult = .success(StubAPI.status(running: true, counts: GenerationCounts(pending: 0, processing: 1, completed: 3, failed: 0, cancelled: 0)))
        let studio = make(api, poll: .milliseconds(30))
        #expect(!studio.running)
        studio.socketStateChanged(.disconnected)
        try? await Task.sleep(for: .milliseconds(400))
        #expect(studio.running)
        #expect(studio.counts.completed == 3)
        studio.close()
    }

    @Test func exportNeedsBothMarks() {
        let studio = make(StubAPI())
        studio.mode = .export
        studio.rangeStart = 2
        #expect(studio.makeStartRequest() == nil)
        #expect(studio.notice != nil)
        studio.rangeEnd = 1
        #expect(studio.makeStartRequest() == nil)
        studio.rangeEnd = 5
        #expect(studio.makeStartRequest()?.rangeDuration == 3)
        studio.close()
    }

    @Test func closedModelIgnoresLateEvents() {
        let studio = make(StubAPI())
        studio.close()
        studio.handle(.queueUpdated(GenerationCounts(pending: 9, processing: 0, completed: 0, failed: 0, cancelled: 0)))
        #expect(studio.counts == .zero)
    }
}

@MainActor
final class BannerBox { var items: [AppBanner] = [] }

@MainActor
final class NoBackgroundGrace: BackgroundGrace {
    func begin(name: String, onExpire: @escaping @MainActor () -> Void) -> Int { 1 }
    func end(_ token: Int) {}
    func setScreenAwake(_ awake: Bool) {}
}
