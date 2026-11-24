import Foundation
@testable import VisoSwapCore
@testable import VisoSwapiOS

/// `APIClientProtocol` stub for view-model tests. Each behavior is a plain value the test sets.
struct StubAPI: APIClientProtocol {
    var baseURL = URL(string: "http://stub.test")!
    var apiKey: String?
    var health: Result<Health, APIError> = .success(StubAPI.okHealth)
    var projects: Result<[Project], APIError> = .success([])
    var projectResult: Result<Project, APIError> = .success(StubAPI.project())
    var statusResult: Result<GenerationStatus, APIError> = .success(StubAPI.status())
    var framesResult: Result<FramesIndexResponse, APIError> = .success(FramesIndexResponse(projectId: "a", frames: []))
    var startResult: Result<GenerationStatus, APIError>?

    static let okHealth = try! JSONDecoder().decode(Health.self, from: Data(#"{"status":"ok"}"#.utf8))

    static func project(_ id: String = "a", name: String = "stub") -> Project {
        try! JSONDecoder().decode(Project.self, from: Data("{\"id\":\"\(id)\",\"name\":\"\(name)\"}".utf8))
    }

    static func status(running: Bool = false, counts: GenerationCounts = .zero) -> GenerationStatus {
        GenerationStatus(projectId: "a", running: running, fullVideoMode: false, currentTime: 0, counts: counts,
                         averageDuration: nil, recording: RecordingInfo(available: false, complete: false, bytes: 0))
    }

    func absolute(_ path: String) -> URL { URL(string: path, relativeTo: baseURL)!.absoluteURL }
    func webSocketURL(projectId: String) -> URL { URL(string: "ws://stub.test/ws/projects/\(projectId)")! }
    func webSocketRequest(projectId: String) -> URLRequest { URLRequest(url: webSocketURL(projectId: projectId)) }
    func authCookie() -> HTTPCookie? { nil }
    func healthInfo() async throws -> Health { try health.get() }

    func listProjects() async throws -> [Project] { try projects.get() }
    func getProject(_ id: String) async throws -> Project { try projectResult.get() }
    func createProject(name: String?) async throws -> Project { try projectResult.get() }
    func deleteProject(_ id: String) async throws {}
    func updateProject(_ id: String, _ patch: ProjectPatch) async throws -> Project { try projectResult.get() }
    func uploadSource(_ id: String, fileURL: URL, progress: TransferProgress?) async throws -> Project {
        progress?(1, 1); return try projectResult.get()
    }
    func setSourceURL(_ id: String, url: String) async throws -> Project { try projectResult.get() }
    func listFaces() async throws -> [Face] { [] }
    func uploadFace(fileURL: URL, progress: TransferProgress?) async throws -> Face { throw APIError(status: 500, message: "stub") }
    func deleteFace(_ id: String, force: Bool) async throws {}
    func activateFace(project: String, faceId: String) async throws -> ActivateFaceResponse { ActivateFaceResponse(assignments: []) }
    func listFrames(_ id: String) async throws -> FramesIndexResponse { try framesResult.get() }
    func status(_ id: String) async throws -> GenerationStatus { try statusResult.get() }
    func startScheduler(_ id: String, _ req: SchedulerStartRequest) async throws -> GenerationStatus {
        try (startResult ?? statusResult).get()
    }
    func stopScheduler(_ id: String, force: Bool) async throws -> GenerationStatus { try statusResult.get() }
    func retryFailed(_ id: String) async throws {}
    func reportPlayback(_ id: String, currentTime: Double, seeked: Bool) async throws -> PlaybackReportResponse {
        PlaybackReportResponse(running: false, currentTime: currentTime)
    }
    func renderPreview(_ id: String, at t: Double) async throws -> RenderPreviewResponse { RenderPreviewResponse(timestamp: t, url: "/x") }
    func listTakes() async throws -> [Take] { [] }
    func deleteTake(_ name: String) async throws {}
    func listComposeJobs() async throws -> [ComposeJob] { [] }
    func compose(_ id: String) async throws -> ComposeJob { throw APIError(status: 500, message: "stub") }
    func cancelComposeJob(_ id: String) async throws -> ComposeJob { throw APIError(status: 500, message: "stub") }
    func forgetComposeJob(_ id: String) async throws {}
    func videoURL(_ project: Project) -> URL? { project.videoSrc.map(absolute) }
    func outputURL(projectId: String) -> URL { absolute("/api/projects/\(projectId)/output") }
    func takeURL(_ take: Take) -> URL { absolute(take.url) }
    func fetchData(_ path: String) async throws -> Data { throw APIError(status: 404, message: "no frame") }
}
