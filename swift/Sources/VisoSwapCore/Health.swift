import Foundation

/// Answer of `GET /api/health` (backend/main.py). That route is unauthenticated, which lets a
/// client tell "backend offline" (request fails) from "wrong access key" (health ok, other routes 401).
/// `auth` and `version` appear once the backend's auth change lands, so they are optional.
public struct Health: Codable, Sendable, Equatable {
    public var status: String
    public var ffmpeg: Bool?
    public var ytdlp: Bool?
    public var defaultBackend: String?
    public var concurrency: Int?
    /// "required" when the backend enforces an access key, "off" otherwise.
    public var auth: String?
    public var version: String?

    public var isOK: Bool { status == "ok" }
    public var authRequired: Bool { auth == "required" }
}
