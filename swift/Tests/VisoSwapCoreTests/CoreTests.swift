import Foundation
import CoreGraphics
import ImageIO
import Testing
@testable import VisoSwapCore

@Suite("Socket, events, index, multipart")
struct CoreTests {
    // MARK: socket policy

    @Test func socketBackoffDoublesToCap() {
        #expect([0, 1, 2, 3, 4, 5, 9].map(ProjectSocket.backoff(attempt:)) == [0.5, 1, 2, 4, 8, 8, 8])
    }

    @Test func socketStopsOnHandshake401And403() {
        #expect(ProjectSocket.decision(failureStatus: 401, attempt: 3) == .stop(status: 401))
        #expect(ProjectSocket.decision(failureStatus: 403, attempt: 0) == .stop(status: 403))
    }

    @Test func socketRetriesOtherFailures() {
        #expect(ProjectSocket.decision(failureStatus: nil, attempt: 2) == .reconnect(after: 2))
        #expect(ProjectSocket.decision(failureStatus: 502, attempt: 0) == .reconnect(after: 0.5))
        #expect(ProjectSocket.decision(failureStatus: 404, attempt: 1) == .reconnect(after: 1))
    }

    @Test func socketStopBeforeStartIsSafe() {
        let s = ProjectSocket(request: URLRequest(url: URL(string: "ws://x.test/ws/projects/a")!), onOpen: {}, onEvent: { _ in })
        s.stop(); s.start()   // stopped sockets never connect
    }

    // MARK: events

    @Test func parseEvents() {
        #expect(SocketEvent.parse(#"{"type":"ping"}"#) == .ping)
        #expect(SocketEvent.parse(#"{"type":"nope"}"#) == nil)
        #expect(SocketEvent.parse("garbage") == nil)
        #expect(SocketEvent.parse(#"{"type":"hello","running":true,"counts":{"pending":1}}"#)
            == .hello(running: true, counts: GenerationCounts(pending: 1, processing: 0, completed: 0, failed: 0, cancelled: 0)))
        #expect(SocketEvent.parse(#"{"type":"generation_completed","timestamp":1.5,"path":"/p","duration":0.2}"#)
            == .generationCompleted(timestamp: 1.5, path: "/p", duration: 0.2))
        #expect(SocketEvent.parse(#"{"type":"generation_failed","timestamp":2,"error":"x"}"#) == .generationFailed(timestamp: 2, error: "x"))
        #expect(SocketEvent.parse(#"{"type":"seek_reprioritized","current_time":9}"#) == .seekReprioritized(currentTime: 9))
    }

    @Test func frameIndexLookups() {
        var i = FrameIndex()
        for t in [3.0, 1.0, 2.0] { i.upsert(FrameIndexEntry(timestamp: t, url: "u\(t)")) }
        #expect(i.atOrBefore(0.5) == nil)
        #expect(i.atOrBefore(2.5)?.timestamp == 2)
        #expect(i.atOrBefore(99)?.timestamp == 3)
        #expect(i.after(1, count: 5).map(\.timestamp) == [2, 3])
    }

    // MARK: multipart

    @Test func multipartBytes() throws {
        let tmp = FileManager.default.temporaryDirectory
        let src = tmp.appendingPathComponent("src-\(UUID().uuidString).bin")
        let dst = tmp.appendingPathComponent("dst-\(UUID().uuidString)")
        try Data([0, 1, 2, 255]).write(to: src)
        defer { try? FileManager.default.removeItem(at: src); try? FileManager.default.removeItem(at: dst) }
        let size = try Multipart.writeBody(to: dst, boundary: "B", fileURL: src, filename: "we\"ird\r\nname.jpg", mimeType: "image/jpeg")
        let out = try Data(contentsOf: dst)
        #expect(Int64(out.count) == size)
        var expected = Data("--B\r\nContent-Disposition: form-data; name=\"file\"; filename=\"weirdname.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8)
        expected.append(Data([0, 1, 2, 255]))
        expected.append(Data("\r\n--B--\r\n".utf8))
        #expect(out == expected)
        #expect(Multipart.contentType(boundary: "B") == "multipart/form-data; boundary=B")
    }
}

// MARK: FrameFetcher

func makePNG(width: Int = 8, height: Int = 6) -> Data {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
    return data as Data
}

final class Counter: @unchecked Sendable {
    private let l = NSLock(); private var cur = 0; private(set) var peak = 0; private(set) var total = 0
    func enter() { l.lock(); cur += 1; total += 1; peak = max(peak, cur); l.unlock() }
    func leave() { l.lock(); cur -= 1; l.unlock() }
}

@Suite("FrameFetcher")
struct FrameFetcherTests {
    @Test func decodesCachesAndDedupes() async throws {
        let counter = Counter()
        let png = makePNG()
        let s = MockServer.make { _ in counter.enter(); defer { counter.leave() }; return MockResponse(headers: ["Content-Type": "image/png"], body: png, delay: 0.05) }
        let f = FrameFetcher(client: s.client())
        #expect(f.cached("/f/1") == nil)
        async let a = f.load("/f/1")
        async let b = f.load("/f/1")
        let (ia, ib) = await (a, b)
        #expect(ia?.width == 8 && ia?.height == 6 && ib != nil)
        #expect(counter.total == 1)            // concurrent callers share one fetch
        #expect(f.cached("/f/1") != nil)
        _ = await f.load("/f/1")
        #expect(counter.total == 1)            // cache hit
        #expect(f.inflightCount == 0)
    }

    @Test func boundsConcurrency() async {
        let counter = Counter()
        let png = makePNG()
        let s = MockServer.make { _ in counter.enter(); defer { counter.leave() }; return MockResponse(body: png, delay: 0.05) }
        let f = FrameFetcher(client: s.client(), maxConcurrent: 2)
        let paths = (0..<8).map { "/f/\($0)" }
        await withTaskGroup(of: Void.self) { g in for p in paths { g.addTask { _ = await f.load(p) } } }
        #expect(counter.total == 8)
        #expect(counter.peak <= 2 && counter.peak >= 1)
        #expect(paths.allSatisfy { f.cached($0) != nil })
    }

    @Test func failureYieldsNilAndIsRetryable() async {
        let n = Counter()
        let s = MockServer.make { _ in n.enter(); defer { n.leave() }; return .json(#"{"detail":"gone"}"#, status: 404) }
        let f = FrameFetcher(client: s.client())
        #expect(await f.load("/f/x") == nil)
        #expect(await f.load("/f/x") == nil)
        #expect(n.total == 2)
    }

    @Test func garbageBodyIsNotCached() async {
        let s = MockServer.make { _ in MockResponse(body: Data("not an image".utf8)) }
        let f = FrameFetcher(client: s.client())
        #expect(await f.load("/f/y") == nil && f.cached("/f/y") == nil)
    }

    @Test func cancelDropsQueuedFetches() async {
        let n = Counter()
        let png = makePNG()
        let s = MockServer.make { _ in n.enter(); defer { n.leave() }; return MockResponse(body: png, delay: 0.2) }
        let f = FrameFetcher(client: s.client(), maxConcurrent: 1)
        let paths = (0..<6).map { "/f/\($0)" }
        f.prefetch(paths)
        try? await Task.sleep(nanoseconds: 50_000_000)
        f.cancelAll()
        try? await Task.sleep(nanoseconds: 500_000_000)
        #expect(n.total < 6)
        #expect(f.inflightCount == 0)
    }

    @Test func downsamplesWhenAsked() async {
        let png = makePNG(width: 200, height: 100)
        let s = MockServer.make { _ in MockResponse(body: png) }
        let f = FrameFetcher(client: s.client(), maxPixelSize: 50)
        let img = await f.load("/f/z")
        #expect(img.map { max($0.width, $0.height) } == 50)
    }

    @Test func stubClientWorks() async {
        let png = makePNG()
        let f = FrameFetcher(client: StubClient(frames: ["/a": png]))
        #expect(await f.load("/a") != nil)
        #expect(await f.load("/missing") == nil)
    }
}
