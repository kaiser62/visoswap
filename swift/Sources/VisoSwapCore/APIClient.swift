import Foundation

public struct APIError: Error, LocalizedError, Sendable {
    public var status: Int
    public var message: String
    public var errorDescription: String? { "HTTP \(status): \(message)" }
}

/// Typed client for the VisoSwap FastAPI backend (see frontend/src/lib/api.ts).
public final class APIClient: @unchecked Sendable {
    public let baseURL: URL
    private let session: URLSession
    private let decoder: JSONDecoder
    private let encoder: JSONEncoder

    public init(baseURL: URL, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
        decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
    }

    /// Resolve a server-relative path (e.g. "/api/projects/x/frame/1.0?v=2") against the base URL.
    public func absolute(_ path: String) -> URL {
        if let u = URL(string: path), u.scheme != nil { return u }
        return URL(string: path, relativeTo: baseURL)?.absoluteURL ?? baseURL
    }

    public func webSocketURL(projectId: String) -> URL {
        var c = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        c.scheme = (c.scheme == "https") ? "wss" : "ws"
        c.path = "/ws/projects/\(projectId)"
        return c.url!
    }

    // MARK: transport

    private func send(_ method: String, _ path: String, body: Data? = nil,
                      contentType: String? = nil, timeout: TimeInterval = 120) async throws -> Data {
        var req = URLRequest(url: absolute(path), timeoutInterval: timeout)
        req.httpMethod = method
        if let body { req.httpBody = body }
        if let contentType { req.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        let (data, resp) = try await session.data(for: req)
        try check(resp, data)
        return data
    }

    private func check(_ resp: URLResponse, _ data: Data) throws {
        guard let http = resp as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else { throw APIError(status: http.statusCode, message: Self.detail(data, http)) }
    }

    static func detail(_ data: Data, _ http: HTTPURLResponse) -> String {
        if let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            if let d = obj["detail"] as? String { return d }
            if let d = obj["detail"] as? [String: Any], let m = d["message"] as? String { return m }
        }
        return HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
    }

    private func get<T: Decodable>(_ path: String, as: T.Type = T.self) async throws -> T {
        try decoder.decode(T.self, from: try await send("GET", path))
    }

    private func post<T: Decodable>(_ path: String, json: (any Encodable)? = nil, timeout: TimeInterval = 120,
                                    as: T.Type = T.self) async throws -> T {
        let body = try json.map { try encoder.encode(AnyEncodable($0)) }
        let data = try await send("POST", path, body: body, contentType: body == nil ? nil : "application/json", timeout: timeout)
        return try decoder.decode(T.self, from: data)
    }

    private func postVoid(_ path: String) async throws { _ = try await send("POST", path) }

    private func multipart(_ path: String, fileURL: URL, field: String = "file") async throws -> Data {
        let boundary = "visoswap-\(UUID().uuidString)"
        // Stream through a temp file: source videos can be many GB.
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("upload-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: tmp.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let out = try FileHandle(forWritingTo: tmp)
        let name = fileURL.lastPathComponent.replacingOccurrences(of: "\"", with: "")
        out.write(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(field)\"; filename=\"\(name)\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
        let input = try FileHandle(forReadingFrom: fileURL)
        while let chunk = try input.read(upToCount: 4 << 20), !chunk.isEmpty { out.write(chunk) }
        try input.close()
        out.write(Data("\r\n--\(boundary)--\r\n".utf8))
        try out.close()
        var req = URLRequest(url: absolute(path), timeoutInterval: 3600)
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let (data, resp) = try await session.upload(for: req, fromFile: tmp)
        try check(resp, data)
        return data
    }

    // MARK: projects

    public func health() async throws -> Bool {
        _ = try await send("GET", "/api/backends", timeout: 5)
        return true
    }
    public func listProjects() async throws -> [Project] { try await get("/api/projects") }
    public func getProject(_ id: String) async throws -> Project { try await get("/api/projects/\(id)") }
    public func createProject(name: String? = nil) async throws -> Project {
        struct Body: Encodable { var name: String }
        return try await post("/api/projects", json: Body(name: name ?? "Untitled project"))
    }
    public func deleteProject(_ id: String) async throws { _ = try await send("DELETE", "/api/projects/\(id)") }
    public func updateProject(_ id: String, _ patch: ProjectPatch) async throws -> Project {
        let data = try await send("PATCH", "/api/projects/\(id)", body: try encoder.encode(patch), contentType: "application/json")
        return try decoder.decode(Project.self, from: data)
    }
    public func uploadSource(_ id: String, fileURL: URL) async throws -> Project {
        try decoder.decode(Project.self, from: try await multipart("/api/projects/\(id)/source", fileURL: fileURL))
    }
    public func setSourceURL(_ id: String, url: String) async throws -> Project {
        struct Body: Encodable { var url: String }
        return try await post("/api/projects/\(id)/url", json: Body(url: url), timeout: 600)
    }

    // MARK: faces

    public func listFaces() async throws -> [Face] { try await get("/api/faces") }
    public func uploadFace(fileURL: URL) async throws -> Face {
        try decoder.decode(Face.self, from: try await multipart("/api/faces", fileURL: fileURL))
    }
    public func deleteFace(_ id: String, force: Bool = false) async throws {
        _ = try await send("DELETE", "/api/faces/\(id)" + (force ? "?force=true" : ""))
    }
    public func activateFace(project: String, faceId: String) async throws -> ActivateFaceResponse {
        struct Body: Encodable { var faceId: String }
        return try await post("/api/projects/\(project)/face", json: Body(faceId: faceId))
    }

    // MARK: generation

    public func listFrames(_ id: String) async throws -> FramesIndexResponse { try await get("/api/projects/\(id)/frames") }
    public func status(_ id: String) async throws -> GenerationStatus { try await get("/api/projects/\(id)/generation/status") }
    public func startScheduler(_ id: String, _ req: SchedulerStartRequest) async throws -> GenerationStatus {
        try await post("/api/projects/\(id)/scheduler/start", json: req, timeout: 300)
    }
    public func stopScheduler(_ id: String, force: Bool = false) async throws -> GenerationStatus {
        try await post("/api/projects/\(id)/scheduler/stop" + (force ? "?force=true" : ""))
    }
    public func retryFailed(_ id: String) async throws { _ = try await send("POST", "/api/projects/\(id)/generation/retry-failed") }
    @discardableResult
    public func reportPlayback(_ id: String, currentTime: Double, seeked: Bool) async throws -> PlaybackReportResponse {
        struct Body: Encodable { var currentTime: Double; var seeked: Bool }
        return try await post("/api/projects/\(id)/playback", json: Body(currentTime: currentTime, seeked: seeked), timeout: 10)
    }
    public func renderPreview(_ id: String, at t: Double) async throws -> RenderPreviewResponse {
        struct Body: Encodable { var t: Double }
        return try await post("/api/projects/\(id)/preview", json: Body(t: t), timeout: 300)
    }

    // MARK: takes + compose

    public func listTakes() async throws -> [Take] { try await get("/api/takes") }
    public func deleteTake(_ name: String) async throws {
        let enc = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
        _ = try await send("DELETE", "/api/takes/\(enc)")
    }
    public func listComposeJobs() async throws -> [ComposeJob] {
        struct R: Decodable { var jobs: [ComposeJob] }
        return try await get("/api/compose/jobs", as: R.self).jobs
    }
    public func compose(_ id: String) async throws -> ComposeJob { try await post("/api/projects/\(id)/compose") }
    public func cancelComposeJob(_ id: String) async throws -> ComposeJob { try await post("/api/compose/jobs/\(id)/cancel") }
    public func forgetComposeJob(_ id: String) async throws { _ = try await send("DELETE", "/api/compose/jobs/\(id)") }

    // MARK: URL builders (streamed by AVPlayer / image loaders, not fetched here)

    public func videoURL(_ project: Project) -> URL? { project.videoSrc.map(absolute) }
    public func outputURL(projectId: String) -> URL { absolute("/api/projects/\(projectId)/output") }
    public func takeURL(_ take: Take) -> URL { absolute(take.url) }

    public func fetchData(_ path: String) async throws -> Data { try await send("GET", path, timeout: 60) }
}

private struct AnyEncodable: Encodable {
    let value: any Encodable
    init(_ v: any Encodable) { value = v }
    func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
}
