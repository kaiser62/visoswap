import Foundation
@testable import VisoSwapCore

/// Minimal `APIClientProtocol` implementation, standing in for what a view-model test would use.
struct StubClient: APIClientProtocol {
    var baseURL = URL(string: "http://stub.test")!
    var apiKey: String? = nil
    var frames: [String: Data] = [:]

    func absolute(_ path: String) -> URL { URL(string: path, relativeTo: baseURL)!.absoluteURL }
    func webSocketURL(projectId: String) -> URL { URL(string: "ws://stub.test/ws/projects/\(projectId)")! }
    func webSocketRequest(projectId: String) -> URLRequest { URLRequest(url: webSocketURL(projectId: projectId)) }
    func authCookie() -> HTTPCookie? { nil }
    func healthInfo() async throws -> Health { Health(status: "ok") }

    private func project(_ id: String = "a", name: String = "stub") -> Project {
        try! JSONDecoder().decode(Project.self, from: Data("{\"id\":\"\(id)\",\"name\":\"\(name)\"}".utf8))
    }
    func listProjects() async throws -> [Project] { [project()] }
    func getProject(_ id: String) async throws -> Project { project(id) }
    func createProject(name: String?) async throws -> Project { project(name: name ?? "stub") }
    func deleteProject(_ id: String) async throws {}
    func updateProject(_ id: String, _ patch: ProjectPatch) async throws -> Project { project(id) }
    func uploadSource(_ id: String, fileURL: URL, progress: TransferProgress?) async throws -> Project {
        progress?(1, 1); return project(id)
    }
    func setSourceURL(_ id: String, url: String) async throws -> Project { project(id) }
    func listFaces() async throws -> [Face] { [] }
    func uploadFace(fileURL: URL, progress: TransferProgress?) async throws -> Face { throw APIError(status: 500, message: "stub") }
    func deleteFace(_ id: String, force: Bool) async throws {}
    func activateFace(project: String, faceId: String) async throws -> ActivateFaceResponse { ActivateFaceResponse(assignments: []) }
    func listFrames(_ id: String) async throws -> FramesIndexResponse { FramesIndexResponse(projectId: id, frames: []) }
    func status(_ id: String) async throws -> GenerationStatus { throw APIError(status: 500, message: "stub") }
    func startScheduler(_ id: String, _ req: SchedulerStartRequest) async throws -> GenerationStatus { throw APIError(status: 500, message: "stub") }
    func stopScheduler(_ id: String, force: Bool) async throws -> GenerationStatus { throw APIError(status: 500, message: "stub") }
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
    func fetchData(_ path: String) async throws -> Data {
        guard let d = frames[path] else { throw APIError(status: 404, message: "no frame") }
        return d
    }
}
