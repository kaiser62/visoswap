import Foundation
import Observation
import Photos
import VisoSwapCore

/// Downloads results (the project's recording or a take) to the phone, then previews, saves to
/// Photos or shares them. Downloads are foreground transfers with resume (docs/ios-app-plan.md 5.4).
@MainActor @Observable
final class ResultsModel {
    private(set) var localFiles: [String: URL] = [:]
    private(set) var savedToPhotos: Set<String> = []
    private(set) var downloading: Set<String> = []
    var message: String?

    private let session: SessionModel
    private let transfers: TransferModel

    init(session: SessionModel, transfers: TransferModel) {
        self.session = session
        self.transfers = transfers
    }

    /// Key for the active recording of a project.
    nonisolated static func recordingKey(_ projectID: String) -> String { "recording:\(projectID)" }
    nonisolated static func takeKey(_ name: String) -> String { "take:\(name)" }

    /// File name for a downloaded result: sanitized, `.mp4`, and `.partial.mp4` when the run did not finish.
    nonisolated static func fileName(base: String, partial: Bool) -> String {
        let clean = base.filter { $0.isLetter || $0.isNumber || " -_.".contains($0) }
            .trimmingCharacters(in: .whitespaces)
        let stem = clean.isEmpty ? "VisoSwap" : clean
        return stem + (partial ? ".partial.mp4" : ".mp4")
    }

    func isLocal(_ key: String) -> Bool { localFiles[key] != nil }

    /// Download the active recording of `project` (only meaningful when `recording.available` and not running).
    func downloadRecording(project: Project, status: GenerationStatus) async {
        guard let api = session.api, let backend = session.backend, let base = backend.url else { return }
        let name = Self.fileName(base: "\(project.name)", partial: !status.recording.complete)
        await download(key: Self.recordingKey(project.id), source: api.outputURL(projectId: project.id),
                       name: name, expected: Int64(status.recording.bytes), api: api, origin: base)
    }

    func downloadTake(_ take: Take) async {
        guard let api = session.api, let base = session.backend?.url else { return }
        await download(key: Self.takeKey(take.name), source: api.takeURL(take), name: take.name,
                       expected: Int64(take.bytes), api: api, origin: base)
    }

    private func download(key: String, source: URL, name: String, expected: Int64,
                          api: any APIClientProtocol, origin: URL) async {
        guard !downloading.contains(key) else { return }
        downloading.insert(key)
        message = nil
        defer { downloading.remove(key) }
        let dest = URL.cachesDirectory.appending(path: "downloads/\(name)")
        do {
            let file = try await transfers.download(source, apiKey: api.apiKey, backendOrigin: origin, to: dest,
                                                    title: name, expectedBytes: expected)
            localFiles[key] = file
            AppLog.shared.log("Downloaded \(name)")
        } catch is CancellationError {
            message = "Download cancelled."
        } catch {
            let banner = AppBanner.from(error, context: "Download")
            message = banner.message + (transfers.hasResumableDownload ? " Tap Download to continue." : "")
            if banner.isConnectionLevel { session.banner = banner }
        }
    }

    func saveToPhotos(_ key: String) async {
        guard let file = localFiles[key] else { return }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            message = "Photos access was not granted. Allow adding to Photos in Settings, or use Share."
            return
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: file)
            }
            savedToPhotos.insert(key)
            message = "Saved to Photos."
        } catch {
            message = "Saving to Photos failed: \(error.localizedDescription)"
        }
    }

    func removeLocal(_ key: String) {
        if let url = localFiles.removeValue(forKey: key) { try? FileManager.default.removeItem(at: url) }
        savedToPhotos.remove(key)
    }
}
