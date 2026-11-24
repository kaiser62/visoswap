import Foundation

/// Everything the apps call on the backend, as a protocol so view models can be tested against stubs.
/// `APIClient` is the production implementation.
public protocol APIClientProtocol: Sendable {
    var baseURL: URL { get }
    var apiKey: String? { get }

    func absolute(_ path: String) -> URL
    func webSocketURL(projectId: String) -> URL
    /// WebSocket handshake request, carrying the access key.
    func webSocketRequest(projectId: String) -> URLRequest
    /// The access key as a cookie for loaders that cannot set headers (AVPlayer). Nil without a key.
    func authCookie() -> HTTPCookie?

    func healthInfo() async throws -> Health

    func listProjects() async throws -> [Project]
    func getProject(_ id: String) async throws -> Project
    func createProject(name: String?) async throws -> Project
    func deleteProject(_ id: String) async throws
    func updateProject(_ id: String, _ patch: ProjectPatch) async throws -> Project
    func uploadSource(_ id: String, fileURL: URL, progress: TransferProgress?) async throws -> Project
    func setSourceURL(_ id: String, url: String) async throws -> Project

    func listFaces() async throws -> [Face]
    func uploadFace(fileURL: URL, progress: TransferProgress?) async throws -> Face
    func deleteFace(_ id: String, force: Bool) async throws
    func activateFace(project: String, faceId: String) async throws -> ActivateFaceResponse

    func listFrames(_ id: String) async throws -> FramesIndexResponse
    func status(_ id: String) async throws -> GenerationStatus
    func startScheduler(_ id: String, _ req: SchedulerStartRequest) async throws -> GenerationStatus
    func stopScheduler(_ id: String, force: Bool) async throws -> GenerationStatus
    func retryFailed(_ id: String) async throws
    @discardableResult
    func reportPlayback(_ id: String, currentTime: Double, seeked: Bool) async throws -> PlaybackReportResponse
    func renderPreview(_ id: String, at t: Double) async throws -> RenderPreviewResponse

    func listTakes() async throws -> [Take]
    func deleteTake(_ name: String) async throws
    func listComposeJobs() async throws -> [ComposeJob]
    func compose(_ id: String) async throws -> ComposeJob
    func cancelComposeJob(_ id: String) async throws -> ComposeJob
    func forgetComposeJob(_ id: String) async throws

    func videoURL(_ project: Project) -> URL?
    func outputURL(projectId: String) -> URL
    func takeURL(_ take: Take) -> URL

    /// GET a server path (or absolute same-origin URL) and return the raw body.
    func fetchData(_ path: String) async throws -> Data
}

public extension APIClientProtocol {
    func createProject() async throws -> Project { try await createProject(name: nil) }
    func uploadSource(_ id: String, fileURL: URL) async throws -> Project {
        try await uploadSource(id, fileURL: fileURL, progress: nil)
    }
    func uploadFace(fileURL: URL) async throws -> Face { try await uploadFace(fileURL: fileURL, progress: nil) }
    func deleteFace(_ id: String) async throws { try await deleteFace(id, force: false) }
    func stopScheduler(_ id: String) async throws -> GenerationStatus { try await stopScheduler(id, force: false) }
}
