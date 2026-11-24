import Foundation

/// In-app log: a ring buffer of recent lines mirrored to `Application Support/visoswap/log.txt`, so a
/// phone without a debugger (LiveContainer) can still show and export what happened. Never log access
/// keys: `addSecret` registers values that are masked in every line as a second line of defence.
final class AppLog: @unchecked Sendable {
    enum Level: String, Sendable { case info = "INFO", warning = "WARN", error = "ERROR" }

    struct Entry: Identifiable, Sendable, Equatable {
        let id: Int
        let date: Date
        let level: Level
        let text: String

        var line: String { "\(date.formatted(.iso8601.time(includingFractionalSeconds: true))) \(level.rawValue) \(text)" }
    }

    static let shared = AppLog(fileURL: AppLog.defaultFileURL)

    static var defaultFileURL: URL {
        URL.applicationSupportDirectory.appending(path: "visoswap/log.txt")
    }

    private let lock = NSLock()
    private let capacity: Int
    private let fileURL: URL?
    private var entries: [Entry] = []
    private var nextID = 0
    private var secrets: Set<String> = []
    private var handle: FileHandle?

    init(fileURL: URL?, capacity: Int = 500) {
        self.fileURL = fileURL
        self.capacity = capacity
        openFile()
    }

    func addSecret(_ secret: String) {
        guard secret.count >= 4 else { return }
        lock.withLock { _ = secrets.insert(secret) }
    }

    func log(_ text: String, level: Level = .info) {
        let entry: Entry = lock.withLock {
            var masked = text
            for secret in secrets { masked = masked.replacing(secret, with: "***") }
            nextID += 1
            let e = Entry(id: nextID, date: .now, level: level, text: masked)
            entries.append(e)
            if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
            return e
        }
        if let data = (entry.line + "\n").data(using: .utf8) {
            lock.withLock { try? handle?.write(contentsOf: data) }
        }
    }

    func snapshot() -> [Entry] { lock.withLock { entries } }

    func clear() {
        lock.withLock {
            entries.removeAll()
            try? handle?.truncate(atOffset: 0)
            try? handle?.seek(toOffset: 0)
        }
    }

    /// File to hand to the share sheet, or nil when file logging is off.
    var exportURL: URL? { fileURL }

    private func openFile() {
        guard let fileURL else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Keep the file small: start fresh when it grew past 256 KB.
        if let size = (try? fm.attributesOfItem(atPath: fileURL.path)[.size] as? Int), size > 256_000 {
            try? fm.removeItem(at: fileURL)
        }
        if !fm.fileExists(atPath: fileURL.path) { fm.createFile(atPath: fileURL.path, contents: nil) }
        handle = try? FileHandle(forWritingTo: fileURL)
        _ = try? handle?.seekToEnd()
    }
}
