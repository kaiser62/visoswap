import Foundation
import Observation
import VisoSwapCore

/// Foreground transfers with progress (docs/ios-app-plan.md 5.4): uploads and downloads run while the
/// app is open; a background-task grace and a kept-awake screen cover short app switches. There is no
/// background URLSession (LiveContainer cannot relaunch the guest for it).
@MainActor @Observable
final class TransferModel {
    private(set) var items: [TransferItem] = []

    @ObservationIgnored private let grace: any BackgroundGrace
    @ObservationIgnored private let downloader = Downloader()
    @ObservationIgnored private var graceToken: Int?
    @ObservationIgnored private var playerAwake = false
    @ObservationIgnored private var resumeData: [String: Data] = [:]

    init(grace: any BackgroundGrace) { self.grace = grace }

    var active: [TransferItem] { items.filter(\.isRunning) }
    var isTransferring: Bool { items.contains(where: \.isRunning) }
    var wasInterrupted: Bool { items.contains { $0.interrupted && $0.isRunning } }

    // MARK: generic wrapper

    /// Run `work` as a tracked transfer. `work` receives a progress callback (sent, total).
    func track<T: Sendable>(_ kind: TransferItem.Kind, title: String,
                            work: (@escaping TransferProgress) async throws -> T) async throws -> T {
        let id = UUID()
        items.append(TransferItem(id: id, kind: kind, title: title))
        beginGraceIfNeeded()
        defer { endGraceIfIdle() }
        let report: TransferProgress = { [weak self] done, total in
            Task { @MainActor in self?.update(id, done: done, total: total) }
        }
        do {
            let result = try await work(report)
            finish(id, .done)
            return result
        } catch is CancellationError {
            finish(id, .cancelled)
            throw CancellationError()
        } catch {
            finish(id, .failed(error.localizedDescription))
            AppLog.shared.log("\(kind.rawValue) \(title) failed: \(error.localizedDescription)", level: .warning)
            throw error
        }
    }

    /// Set progress for an item whose progress is a plain 0...1 fraction (the transcode).
    func setFraction(_ id: UUID, _ fraction: Double) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].fraction = min(max(fraction, 0), 1)
    }

    func clearFinished() { items.removeAll { !$0.isRunning } }

    // MARK: download

    /// Download `source` to `destination` with the access-key header (only when `source` is on the
    /// backend's origin). A failed download keeps its resume data: calling again with the same source continues it.
    func download(_ source: URL, apiKey: String?, backendOrigin: URL, to destination: URL,
                  title: String, expectedBytes: Int64 = 0) async throws -> URL {
        var request = URLRequest(url: source, timeoutInterval: 60)
        if let apiKey, Self.sameOrigin(source, backendOrigin) {
            request.setValue(apiKey, forHTTPHeaderField: APIClient.keyHeader)
        }
        let cacheKey = source.absoluteString
        let resume = resumeData[cacheKey]
        do {
            let url = try await track(.download, title: title) { report in
                try await self.downloader.download(request, to: destination, resumeData: resume,
                                                   expectedBytes: expectedBytes, progress: report)
            }
            resumeData[cacheKey] = nil
            return url
        } catch let failure as Downloader.Failure {
            if let data = failure.resumeData { resumeData[cacheKey] = data }
            throw failure.underlying
        }
    }

    var hasResumableDownload: Bool { !resumeData.isEmpty }

    static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        func origin(_ u: URL) -> String {
            let scheme = u.scheme?.lowercased() ?? ""
            let port = u.port ?? (scheme == "https" ? 443 : 80)
            return "\(scheme)://\(u.host()?.lowercased() ?? ""):\(port)"
        }
        return origin(a) == origin(b)
    }

    // MARK: internals

    private func update(_ id: UUID, done: Int64, total: Int64) {
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].isRunning else { return }
        guard done >= items[i].bytesDone else { return }
        items[i].bytesDone = done
        items[i].bytesTotal = total
        items[i].fraction = total > 0 ? min(Double(done) / Double(total), 1) : nil
    }

    private func finish(_ id: UUID, _ state: TransferItem.State) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].state = state
        if state == .done { items[i].fraction = 1 }
    }

    /// The player keeps the screen on while video plays (Controls > Keep screen awake).
    func setPlayerAwake(_ awake: Bool) {
        playerAwake = awake
        grace.setScreenAwake(awake || isTransferring)
    }

    private func beginGraceIfNeeded() {
        grace.setScreenAwake(true)
        guard graceToken == nil else { return }
        graceToken = grace.begin(name: "visoswap-transfer") { [weak self] in
            guard let self else { return }
            AppLog.shared.log("Background time expired during a transfer; keep VisoSwap open", level: .warning)
            for i in self.items.indices where self.items[i].isRunning { self.items[i].interrupted = true }
            self.graceToken = nil
        }
    }

    private func endGraceIfIdle() {
        guard !isTransferring else { return }
        grace.setScreenAwake(playerAwake)
        if let token = graceToken { grace.end(token); graceToken = nil }
    }
}
