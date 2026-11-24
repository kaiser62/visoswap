import Foundation
import VisoSwapCore

// Offline logic checks:  swift run visoswap-smoke --selftest
// Live smoke test of VisoSwapCore against a running backend.
//   swift run visoswap-smoke [baseURL] [projectId]
let selftest = CommandLine.arguments.contains("--selftest")
let args = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("--") }
let base = URL(string: args.first ?? "http://127.0.0.1:8765")!
let key = ProcessInfo.processInfo.environment["VISOSWAP_KEY"]
let client = APIClient(baseURL: base, apiKey: key)
final class Flag: @unchecked Sendable {
    private let l = NSLock(); private var v = false
    func set() { l.lock(); v = true; l.unlock() }
    var value: Bool { l.lock(); defer { l.unlock() }; return v }
}
var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    print((ok ? "PASS" : "FAIL"), name, ok ? "" : detail())
    if !ok { failures += 1 }
}

func runSelftest() throws {
    var i = FrameIndex()
    for t in [3.0, 1.0, 2.0] { i.upsert(FrameIndexEntry(timestamp: t, url: "u\(t)")) }
    check("atOrBefore before first is nil", i.atOrBefore(0.5) == nil)
    check("atOrBefore mid", i.atOrBefore(2.5)?.timestamp == 2)
    check("atOrBefore exact", i.atOrBefore(3)?.timestamp == 3)
    check("atOrBefore past end", i.atOrBefore(99)?.timestamp == 3)
    check("after()", i.after(1, count: 5).map(\.timestamp) == [2, 3])
    i.upsert(FrameIndexEntry(timestamp: 2, url: "new"))
    check("upsert replaces", i.count == 3 && i.atOrBefore(2)?.url == "new")
    check("socket ping", SocketEvent.parse(#"{"type":"ping"}"#) == .ping)
    check("socket unknown", SocketEvent.parse(#"{"type":"nope"}"#) == nil)
    check("socket garbage", SocketEvent.parse("garbage") == nil)
    check("socket queue_updated", SocketEvent.parse(#"{"type":"queue_updated","pending":3,"processing":1,"completed":2,"failed":0,"cancelled":0}"#)
        == .queueUpdated(GenerationCounts(pending: 3, processing: 1, completed: 2, failed: 0, cancelled: 0)))
    let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase
    let p = try d.decode(Project.self, from: Data(#"{"id":"a","name":"n","has_video":true,"video_src":"/api/projects/a/video","fps":12.0,"extra":1}"#.utf8))
    check("project decode", p.videoSrc == "/api/projects/a/video" && p.fps == 12)
    let c = APIClient(baseURL: URL(string: "http://h:1")!)
    check("absolute url", c.absolute("/x/y?v=1").absoluteString == "http://h:1/x/y?v=1")
    check("ws url", c.webSocketURL(projectId: "a").absoluteString == "ws://h:1/ws/projects/a")
    let e = JSONEncoder(); e.keyEncodingStrategy = .convertToSnakeCase
    let s = String(data: try e.encode(SchedulerStartRequest(currentTime: 1, generationMode: "stream")), encoding: .utf8)!
    check("start request snake_case, nil omitted", s.contains("current_time") && s.contains("generation_mode") && !s.contains("range_start"), s)
}

if selftest {
    do { try runSelftest() } catch { check("selftest threw", false, "\(error)") }
    exit(failures == 0 ? 0 : 1)
}

do {
    check("health", try await client.health())
    let projects = try await client.listProjects()
    check("listProjects", true, "\(projects.count) projects")
    let faces = try await client.listFaces()
    check("listFaces", true, "\(faces.count) faces")
    _ = try await client.listTakes()
    check("listTakes", true)
    _ = try await client.listComposeJobs()
    check("listComposeJobs", true)

    let pid = args.count > 1 ? args[1] : projects.first(where: { $0.hasVideo == true && $0.sourceFaceId != nil })?.id
    if let pid {
        let p = try await client.getProject(pid)
        check("getProject", p.id == pid && p.videoSrc != nil, "\(p)")
        let st = try await client.status(pid)
        check("status", st.projectId == pid)
        let idx = FrameIndex(response: try await client.listFrames(pid))
        check("frameIndex", true, "\(idx.count) completed")
        if let e = idx.entries.first {
            let data = try await client.fetchData(e.url)
            check("fetchFrame", data.count > 1000, "\(data.count) bytes")
            check("atOrBefore", idx.atOrBefore(e.timestamp + 0.001)?.timestamp == e.timestamp)
            check("noFutureFrame", idx.atOrBefore(e.timestamp - 0.001) == nil)
        }
        // Live socket: expect a hello event.
        let got = Flag()
        let sock = ProjectSocket(request: client.webSocketRequest(projectId: pid), onOpen: {}, onEvent: { ev in
            if case .hello = ev { got.set() }
        })
        sock.start()
        var waited = 0
        while !got.value && waited < 50 { try await Task.sleep(nanoseconds: 100_000_000); waited += 1 }
        check("websocket hello", got.value)
        sock.stop()
    } else {
        print("SKIP project-specific checks: no project with video + face")
    }
} catch {
    check("unexpected error", false, "\(error)")
}
exit(failures == 0 ? 0 : 1)
