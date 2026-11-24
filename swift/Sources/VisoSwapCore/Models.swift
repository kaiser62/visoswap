import Foundation

// Mirrors frontend/src/types.ts and the backend's pydantic/_public payloads.
// Decoding uses `.convertFromSnakeCase`; every field the backend may omit or
// null is optional.

public struct Project: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var hasVideo: Bool?
    public var videoSrc: String?
    public var effectiveInterval: Double?
    public var fps: Double?
    public var sourceFaceId: String?
    public var videoFilename: String?
    public var interval: Double?
    public var generationMode: String?
    public var fullVideoMode: Bool?
    public var processingScale: Double?
    public var duration: Double?
    public var width: Int?
    public var height: Int?
    public var updatedAt: Double?
    public var status: String?
    /// Async failure detail (e.g. a URL bind that failed after the request returned). Set with status "error".
    public var error: String?
    /// Present on `GET /api/projects/{id}` only, not in the list.
    public var counts: GenerationCounts?
    public var lookahead: Double?
    /// Seconds of generated frames stream mode keeps ahead of the playhead (backend default 15).
    public var streamBuffer: Double?
}

public struct FrameEntry: Codable, Hashable, Sendable {
    public var timestamp: Double
    public var status: String
    public var priority: Int?
    public var duration: Double?
    public var attempts: Int?
    public var error: String?
    public var url: String?
}

public struct FramesIndexResponse: Codable, Sendable {
    public var projectId: String
    public var interval: Double?
    public var duration: Double?
    public var frames: [FrameEntry]
}

public struct GenerationCounts: Codable, Hashable, Sendable {
    public var pending: Int
    public var processing: Int
    public var completed: Int
    public var failed: Int
    public var cancelled: Int
    public init(pending: Int, processing: Int, completed: Int, failed: Int, cancelled: Int) {
        self.pending = pending; self.processing = processing; self.completed = completed
        self.failed = failed; self.cancelled = cancelled
    }
    public static let zero = GenerationCounts(pending: 0, processing: 0, completed: 0, failed: 0, cancelled: 0)
}

public struct RecordingInfo: Codable, Hashable, Sendable {
    public var available: Bool
    public var complete: Bool
    public var bytes: Int
}

public struct GenerationStatus: Codable, Sendable {
    public var projectId: String
    public var running: Bool
    public var fullVideoMode: Bool
    public var currentTime: Double
    public var counts: GenerationCounts
    public var averageDuration: Double?
    public var recording: RecordingInfo
}

public struct Face: Codable, Identifiable, Hashable, Sendable {
    public var faceId: String
    public var displayName: String?
    public var group: String?
    public var bytes: Int
    public var url: String
    public var thumbnailUrl: String?
    public var id: String { faceId }
}

public struct ActivateFaceResponse: Codable, Sendable {
    public struct Assignment: Codable, Sendable {
        public var faceId: String
        public var thumbnailUrl: String?
    }
    public var assignments: [Assignment]
}

public struct RenderPreviewResponse: Codable, Sendable {
    public var timestamp: Double
    public var url: String
}

public struct Take: Codable, Identifiable, Hashable, Sendable {
    public var name: String
    public var bytes: Int
    public var modified: Double
    public var partial: Bool
    public var url: String
    public var id: String { name }
}

public struct ComposeJob: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var projectId: String
    public var projectName: String
    public var state: String
    public var createdAt: Double
    public var startedAt: Double?
    public var finishedAt: Double?
    public var framesWritten: Int
    public var totalFrames: Int
    public var outputName: String?
    public var error: String?
}

public struct PlaybackReportResponse: Codable, Sendable {
    public var running: Bool
    public var currentTime: Double
    /// Generation window around the playhead; only present while a run is active.
    public var windowStart: Double?
    public var windowEnd: Double?
}

/// POST /api/projects/{id}/scheduler/start body. Nil fields are omitted.
public struct SchedulerStartRequest: Encodable, Sendable {
    public var fullVideo: Bool?
    public var currentTime: Double?
    public var rangeStart: Double?
    public var rangeDuration: Double?
    public var generationMode: String?

    public init(fullVideo: Bool? = nil, currentTime: Double? = nil, rangeStart: Double? = nil,
                rangeDuration: Double? = nil, generationMode: String? = nil) {
        self.fullVideo = fullVideo
        self.currentTime = currentTime
        self.rangeStart = rangeStart
        self.rangeDuration = rangeDuration
        self.generationMode = generationMode
    }
}

/// Partial update for PATCH /api/projects/{id}.
public struct ProjectPatch: Encodable, Sendable {
    public var name: String?
    public var interval: Double?
    public var generationMode: String?
    public var fullVideoMode: Bool?
    public var processingScale: Double?

    public init(name: String? = nil, interval: Double? = nil, generationMode: String? = nil,
                fullVideoMode: Bool? = nil, processingScale: Double? = nil) {
        self.name = name
        self.interval = interval
        self.generationMode = generationMode
        self.fullVideoMode = fullVideoMode
        self.processingScale = processingScale
    }
}

/// WebSocket events from backend/api/ws.py and the scheduler. Unknown types decode to `nil`.
public enum SocketEvent: Sendable, Equatable {
    case hello(running: Bool, counts: GenerationCounts)
    case ping
    case schedulerStarted
    case schedulerStopped
    case seekReprioritized(currentTime: Double)
    case queueUpdated(GenerationCounts)
    case generationStarted(timestamp: Double)
    case generationCompleted(timestamp: Double, path: String?, duration: Double?)
    case generationFailed(timestamp: Double, error: String)

    public static func parse(_ text: String) -> SocketEvent? {
        guard let data = text.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = obj["type"] as? String else { return nil }
        func num(_ k: String) -> Double? { (obj[k] as? NSNumber)?.doubleValue }
        func counts(_ o: [String: Any]) -> GenerationCounts {
            func i(_ k: String) -> Int { (o[k] as? NSNumber)?.intValue ?? 0 }
            return GenerationCounts(pending: i("pending"), processing: i("processing"),
                                    completed: i("completed"), failed: i("failed"), cancelled: i("cancelled"))
        }
        switch type {
        case "hello":
            return .hello(running: (obj["running"] as? Bool) ?? false,
                          counts: counts((obj["counts"] as? [String: Any]) ?? [:]))
        case "ping": return .ping
        case "scheduler_started": return .schedulerStarted
        case "scheduler_stopped": return .schedulerStopped
        case "seek_reprioritized": return .seekReprioritized(currentTime: num("current_time") ?? 0)
        case "queue_updated": return .queueUpdated(counts(obj))
        case "generation_started": return .generationStarted(timestamp: num("timestamp") ?? 0)
        case "generation_completed":
            return .generationCompleted(timestamp: num("timestamp") ?? 0, path: obj["path"] as? String,
                                        duration: num("duration"))
        case "generation_failed":
            return .generationFailed(timestamp: num("timestamp") ?? 0, error: (obj["error"] as? String) ?? "")
        default: return nil
        }
    }
}
