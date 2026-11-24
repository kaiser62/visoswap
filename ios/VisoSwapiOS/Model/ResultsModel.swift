import Foundation
import Observation
import Photos
import VisoSwapCore

/// Downloads results (the project's recording or a take) to the phone, then previews, saves to
/// Photos or shares them. Downloads are foreground transfers with resume (docs/ios-app-plan.md 5.4).
@MainActor @Observable
final class ResultsModel {
    private(set) var localFiles: [String: URL] = [:]
    /// What each local file was downloaded from (size and completeness), so a newer recording is not mistaken for it.
    private var signatures: [String: String] = [:]
    private(set) var savedToPhotos: Set<String> = []
    private(set) var downloading: Set<String> = []
    var message: String?
    /// Set when the last Save to Photos was refused; the card shows why and, when possible, a Settings link.
    private(set) var photosProblem: PhotosAccess?

    /// Asks the system for add-only Photos access. Replaced in tests.
    @ObservationIgnored var requestPhotosAccess: @Sendable () async -> PhotosAccess = {
        PhotosAccess(await PHPhotoLibrary.requestAuthorization(for: .addOnly))
    }
    /// Adds the video to Photos. Replaced in tests.
    @ObservationIgnored var addVideoToPhotos: @Sendable (URL) async throws -> Void = { try await ResultsModel.addVideo($0) }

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

    nonisolated static func signature(_ recording: RecordingInfo) -> String { "\(recording.bytes)-\(recording.complete)" }

    /// The downloaded file for `key`, only if it still matches `signature`. A stale file is ignored (and overwritten by the next download).
    func local(_ key: String, matching signature: String) -> URL? {
        guard let url = localFiles[key] else { return nil }
        return signatures[key] == signature ? url : nil
    }

    /// Download the active recording of `project` (only meaningful when `recording.available` and not running).
    func downloadRecording(project: Project, status: GenerationStatus) async {
        guard let api = session.api, let backend = session.backend, let base = backend.url else { return }
        let name = Self.fileName(base: "\(project.name)", partial: !status.recording.complete)
        await download(key: Self.recordingKey(project.id), source: api.outputURL(projectId: project.id),
                       name: name, expected: Int64(status.recording.bytes), signature: Self.signature(status.recording), api: api, origin: base)
    }

    func registerLocal(_ key: String, file: URL, signature: String) {
        localFiles[key] = file
        signatures[key] = signature
    }

    func downloadTake(_ take: Take) async {
        guard let api = session.api, let base = session.backend?.url else { return }
        await download(key: Self.takeKey(take.name), source: api.takeURL(take), name: take.name,
                       expected: Int64(take.bytes), signature: "\(take.bytes)", api: api, origin: base)
    }

    private func download(key: String, source: URL, name: String, expected: Int64, signature: String,
                          api: any APIClientProtocol, origin: URL) async {
        guard !downloading.contains(key) else { return }
        downloading.insert(key)
        message = nil
        defer { downloading.remove(key) }
        let dest = URL.cachesDirectory.appending(path: "downloads/\(name)")
        do {
            let file = try await transfers.download(source, apiKey: api.apiKey, backendOrigin: origin, to: dest,
                                                    title: name, expectedBytes: expected)
            registerLocal(key, file: file, signature: signature)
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
        let access = await requestPhotosAccess()
        guard access.canSave else {
            photosProblem = access
            message = nil
            return
        }
        photosProblem = nil
        do {
            try await addVideoToPhotos(file)
            savedToPhotos.insert(key)
            message = access == .limited ? "Saved to Photos. Access is limited to selected photos, which does not affect saving." : "Saved to Photos."
        } catch {
            message = "Saving to Photos failed: \(error.localizedDescription)"
        }
    }

    /// Runs the Photos change block off the main actor: Photos calls it on its own queue, and a
    /// main-actor closure there traps in the executor check.
    private nonisolated static func addVideo(_ file: URL) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: file)
        }
    }

    func removeLocal(_ key: String) {
        if let url = localFiles.removeValue(forKey: key) { try? FileManager.default.removeItem(at: url) }
        savedToPhotos.remove(key)
        signatures[key] = nil
    }
}
