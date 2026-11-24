import Foundation

/// Typed client for the VisoSwap FastAPI backend (see frontend/src/lib/api.ts).
///
/// When `apiKey` is set it is sent as `X-VisoSwap-Key` on every request whose URL has the same
/// origin (scheme, host, port) as `baseURL`, and never on absolute URLs pointing elsewhere.
public final class APIClient: APIClientProtocol, @unchecked Sendable {
    public static let keyHeader = "X-VisoSwap-Key"
    public static let keyCookie = "visoswap_key"

    public let baseURL: URL
    public let apiKey: String?
    private let session: URLSession
    private let decoder: JSONDecoder
    private let encoder: JSONEncoder

    public init(baseURL: URL, apiKey: String? = nil, session: URLSession = .shared) {
        self.baseURL = baseURL
        let trimmed = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.apiKey = (trimmed?.isEmpty ?? true) ? nil : trimmed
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

    // MARK: access key

    /// True when `url` points at the same scheme, host and port as the backend. A `ws`/`wss` URL
    /// counts as the matching `http`/`https` origin.
    public func isSameOrigin(_ url: URL) -> Bool {
        func origin(_ u: URL) -> (String, String, Int)? {
            guard var scheme = u.scheme?.lowercased(), let host = u.host?.lowercased() else { return nil }
            if scheme == "ws" { scheme = "http" } else if scheme == "wss" { scheme = "https" }
            let port = u.port ?? (scheme == "https" ? 443 : 80)
            return (scheme, host, port)
        }
        guard let a = origin(url), let b = origin(baseURL) else { return false }
        return a == b
    }

    /// Build a request for `url`, attaching the access key only when it is the backend's origin.
    public func makeRequest(_ url: URL, method: String = "GET", timeout: TimeInterval = 120) -> URLRequest {
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        if let apiKey, isSameOrigin(url) { req.setValue(apiKey, forHTTPHeaderField: Self.keyHeader) }
        return req
    }

    /// Handshake request for the project WebSocket, carrying the access key header.
    public func webSocketRequest(projectId: String) -> URLRequest {
        makeRequest(webSocketURL(projectId: projectId), timeout: 120)
    }

    /// Cookie form of the key, for loaders that cannot send headers (AVPlayer via
    /// `AVURLAssetHTTPCookiesKey`, `<img>`-style loaders). Nil when no key is set.
    public func authCookie() -> HTTPCookie? {
        guard let apiKey, let host = baseURL.host else { return nil }
        var props: [HTTPCookiePropertyKey: Any] = [
            .name: Self.keyCookie, .value: apiKey, .domain: host, .path: "/",
        ]
        if baseURL.scheme == "https" { props[.secure] = "TRUE" }
        return HTTPCookie(properties: props)
    }

    // MARK: transport

    private func transport<T>(_ op: () async throws -> T) async throws -> T {
        do { return try await op() }
        catch let e as APIError { throw e }
        catch let e as URLError where e.code != .cancelled { throw APIError.from(e) }
    }

    private func send(_ method: String, _ path: String, body: Data? = nil,
                      contentType: String? = nil, timeout: TimeInterval = 120) async throws -> Data {
        var req = makeRequest(absolute(path), method: method, timeout: timeout)
        if let body { req.httpBody = body }
        if let contentType { req.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        return try await transport {
            let (data, resp) = try await session.data(for: req)
            try check(resp, data)
            return data
        }
    }

    private func check(_ resp: URLResponse, _ data: Data) throws {
        guard let http = resp as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.from(status: http.statusCode, data: data, headers: http.allHeaderFields)
        }
    }

    private func decode<T: Decodable>(_ data: Data, as: T.Type = T.self) throws -> T {
        do { return try decoder.decode(T.self, from: data) } catch { throw APIError.decoding(error) }
    }

    private func get<T: Decodable>(_ path: String, timeout: TimeInterval = 30, as: T.Type = T.self) async throws -> T {
        try decode(try await send("GET", path, timeout: timeout))
    }

    private func post<T: Decodable>(_ path: String, json: (any Encodable)? = nil, timeout: TimeInterval = 120,
                                    as: T.Type = T.self) async throws -> T {
        let body = try json.map { try encoder.encode(AnyEncodable($0)) }
        let data = try await send("POST", path, body: body, contentType: body == nil ? nil : "application/json", timeout: timeout)
        return try decode(data)
    }

    private func multipart(_ path: String, fileURL: URL, filename: String? = nil, mimeType: String = "application/octet-stream",
                           progress: TransferProgress?) async throws -> Data {
        let boundary = Multipart.newBoundary()
        // Stream through a temp file: source videos can be many GB.
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("upload-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Multipart.writeBody(to: tmp, boundary: boundary, fileURL: fileURL, filename: filename, mimeType: mimeType)
        var req = makeRequest(absolute(path), method: "POST", timeout: 3600)
        req.setValue(Multipart.contentType(boundary: boundary), forHTTPHeaderField: "Content-Type")
        let delegate = progress.map { UploadProgressDelegate($0) }
        return try await transport {
            let (data, resp) = try await session.upload(for: req, fromFile: tmp, delegate: delegate)
            try check(resp, data)
            return data
        }
    }

    // MARK: health

    /// `GET /api/health`: liveness plus the backend's auth mode. Throws unless `status == "ok"`.
    public func healthInfo() async throws -> Health {
        let h: Health = try await get("/api/health", timeout: 10)
        guard h.isOK else { throw APIError(status: 200, message: "backend reports status \"\(h.status)\"") }
        return h
    }

    /// Kept for existing callers: true when the backend answers health, otherwise throws.
    public func health() async throws -> Bool {
        _ = try await healthInfo()
        return true
    }

    // MARK: projects

    public func listProjects() async throws -> [Project] { try await get("/api/projects") }
    public func getProject(_ id: String) async throws -> Project { try await get("/api/projects/\(id)") }
    public func createProject(name: String?) async throws -> Project {
        struct Body: Encodable { var name: String }
        return try await post("/api/projects", json: Body(name: name ?? "Untitled project"))
    }
    public func deleteProject(_ id: String) async throws { _ = try await send("DELETE", "/api/projects/\(id)") }
    public func updateProject(_ id: String, _ patch: ProjectPatch) async throws -> Project {
        let data = try await send("PATCH", "/api/projects/\(id)", body: try encoder.encode(patch), contentType: "application/json")
        return try decode(data)
    }
    public func uploadSource(_ id: String, fileURL: URL, progress: TransferProgress?) async throws -> Project {
        try decode(try await multipart("/api/projects/\(id)/source", fileURL: fileURL, progress: progress))
    }
    public func setSourceURL(_ id: String, url: String) async throws -> Project {
        struct Body: Encodable { var url: String }
        return try await post("/api/projects/\(id)/url", json: Body(url: url), timeout: 600)
    }

    // MARK: faces

    public func listFaces() async throws -> [Face] { try await get("/api/faces") }
    public func uploadFace(fileURL: URL, progress: TransferProgress?) async throws -> Face {
        try decode(try await multipart("/api/faces", fileURL: fileURL, progress: progress))
    }
    public func deleteFace(_ id: String, force: Bool) async throws {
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
    public func stopScheduler(_ id: String, force: Bool) async throws -> GenerationStatus {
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
