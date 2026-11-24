import Foundation
import Observation
import VisoSwapCore

/// State and pipeline of the New Project screen: pick a video, choose quality, pick the source face,
/// then create the project, (compress and) upload, activate the face and start the run.
@MainActor @Observable
final class NewProjectModel {
    enum Phase: Equatable {
        case idle
        case creating
        case compressing
        case uploading
        case fetchingURL
        case activatingFace
        case starting
        case done(projectID: String)
        case failed(String)

        var isBusy: Bool {
            switch self {
            case .idle, .done, .failed: false
            default: true
            }
        }
    }

    // Inputs
    private(set) var video: VideoInfo?
    var urlText = ""
    var quality: UploadQuality = .p720
    var trimStart: Double = 0
    /// Length of the kept clip in seconds; nil keeps the whole video.
    var trimLength: Double?
    var selectedFaceID: String?
    var mode: RunMode = .live

    // Pipeline
    private(set) var phase: Phase = .idle
    /// Set when a step failed in a way the user can fix by trimming or lowering quality.
    private(set) var overCapActual: Int64?

    let session: SessionModel
    let transfers: TransferModel
    @ObservationIgnored private var createdProjectID: String?
    @ObservationIgnored private var sourceUploaded = false
    @ObservationIgnored private var compressedURL: URL?
    @ObservationIgnored private var compressedKey: String?

    init(session: SessionModel, transfers: TransferModel) {
        self.session = session
        self.transfers = transfers
        if let p = session.backend { quality = p.defaultQuality }
    }

    // MARK: derived

    var backend: BackendProfile? { session.backend }
    /// Upload size limit of the selected backend path; nil on the LAN.
    var cap: Int64? { backend?.uploadCapBytes }

    var usesURL: Bool { video == nil && !urlText.trimmingCharacters(in: .whitespaces).isEmpty }

    var keptDuration: Double {
        guard let video else { return 0 }
        return min(trimLength ?? video.duration, max(video.duration - trimStart, 0))
    }

    var isTrimmed: Bool { (trimLength ?? 0) > 0 && keptDuration < (video?.duration ?? 0) - 0.05 }

    func estimate(for q: UploadQuality) -> Int64 {
        guard let video else { return 0 }
        return UploadEstimate.bytes(quality: q, duration: q == .original ? video.duration : keptDuration, sourceBytes: video.bytes)
    }

    /// Qualities worth offering: Original always, and a transcode only when it comes out smaller than the
    /// source (or when Original is over the cap, so the transcode is the only way to upload). Never an
    /// upscale in size.
    func isOffered(_ q: UploadQuality) -> Bool {
        guard let video, q != .original else { return true }
        return estimate(for: q) < video.bytes || !fits(.original)
    }

    var offeredQualities: [UploadQuality] { UploadQuality.allCases.filter(isOffered) }

    func fits(_ q: UploadQuality) -> Bool {
        guard let cap else { return true }
        return estimate(for: q) <= cap
    }

    /// Longest clip that fits under the cap at the chosen quality; nil when no trim is needed or possible.
    var maxFittingDuration: Double? {
        guard let cap else { return nil }
        return UploadEstimate.maxDuration(quality: quality == .original ? .p480 : quality, cap: cap)
    }

    /// Whole video does not fit even at 480p, so the user must trim (or use a LAN backend).
    var needsTrim: Bool {
        guard let video, let cap else { return false }
        return UploadEstimate.bytes(quality: .p480, duration: video.duration, sourceBytes: video.bytes) > cap
    }

    var selectedFace: Face? { session.faces.first { $0.faceId == selectedFaceID } }

    /// Why Start is disabled, or nil when it can run.
    var blocker: String? {
        if backend == nil { return "Choose a backend in Controls first." }
        if phase.isBusy { return "Working..." }
        if video == nil && !usesURL { return "Pick a video or paste a URL." }
        if selectedFace == nil { return "Pick a source face." }
        if video != nil {
            if quality == .original, !fits(.original) { return "Original is over the upload limit. Choose 720p or 480p." }
            if quality != .original, !fits(quality) {
                return "Still over the upload limit at \(quality.title). Trim the clip, use 480p, or switch to a LAN backend."
            }
        }
        return nil
    }

    var canStart: Bool { blocker == nil }

    // MARK: inputs

    func setVideo(_ info: VideoInfo) {
        video = info
        urlText = ""
        trimStart = 0
        trimLength = nil
        overCapActual = nil
        phase = .idle
        createdProjectID = nil; sourceUploaded = false
        compressedURL = nil; compressedKey = nil
        // Default quality for the backend, stepped down until it fits the cap.
        quality = backend?.defaultQuality ?? .p720
        if !isOffered(quality) { quality = .original }
        if !fits(quality) { quality = [UploadQuality.p720, .p480].first(where: { fits($0) && isOffered($0) }) ?? .p480 }
    }

    func clearVideo() {
        video = nil
        phase = .idle
        createdProjectID = nil; sourceUploaded = false
        compressedURL = nil; compressedKey = nil
        PickedMovie.purgeTemp()
    }

    /// Trim so the clip fits under the cap at the current quality (keeps the start, drops the end).
    func trimToFit() {
        guard let limit = maxFittingDuration, let video else { return }
        if quality == .original { quality = .p480 }
        trimStart = min(trimStart, max(video.duration - 1, 0))
        trimLength = min(limit * 0.97, video.duration - trimStart)
    }

    // MARK: pipeline

    /// Run the whole pipeline. Returns the project id on success. Safe to call again after a failure:
    /// finished steps (project created, source uploaded) are not repeated.
    @discardableResult
    func start() async -> String? {
        guard canStart, let api = session.api, let face = selectedFace else { return nil }
        let mine = session.epoch
        overCapActual = nil
        do {
            let projectID = try await ensureProject(api: api)
            if !sourceUploaded { try await sendSource(projectID: projectID, api: api) }
            phase = .activatingFace
            guard await session.activate(face, project: projectID) else { throw StepFailed("Could not set the source face.") }
            phase = .starting
            var patch = ProjectPatch(generationMode: mode.backendMode)
            if let scale = backend?.processingScale, scale != 1 { patch.processingScale = scale }
            if let p = try? await api.updateProject(projectID, patch) { session.replace(p) }
            guard mine == session.epoch else { return nil }
            session.open(projectID)
            if let studio = session.studio {
                studio.mode = mode
                await studio.startRun()
            }
            PickedMovie.purgeTemp()
            phase = .done(projectID: projectID)
            return projectID
        } catch is CancellationError {
            phase = .idle
            return nil
        } catch let e as VideoCompressor.Failure {
            if case .overCap(let actual, _) = e { overCapActual = actual }
            phase = .failed(e.localizedDescription)
            return nil
        } catch {
            let message = (error as? StepFailed)?.message ?? AppBanner.from(error, context: "Start").message
            AppLog.shared.log("New project failed: \(message)", level: .warning)
            session.fail(error, "Start", epoch: mine)
            phase = .failed(message)
            return nil
        }
    }

    private struct StepFailed: Error { let message: String; init(_ m: String) { message = m } }

    private func ensureProject(api: any APIClientProtocol) async throws -> String {
        if let id = createdProjectID { return id }
        phase = .creating
        let name = video.map { ($0.displayName as NSString).deletingPathExtension } ?? "Remote video"
        guard let p = await session.createProject(name: name) else { throw StepFailed("Could not create the project.") }
        createdProjectID = p.id
        return p.id
    }

    private func sendSource(projectID: String, api: any APIClientProtocol) async throws {
        if let video {
            let file = try await prepareFile(video)
            phase = .uploading
            let label = "\(quality.title) · \((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0).formatted(.byteCount(style: .file)) } ?? "")"
            do {
                let project = try await transfers.track(.upload, title: label) { report in
                    try await api.uploadSource(projectID, fileURL: file, progress: report)
                }
                session.replace(project)
            } catch {
                // A timeout or 524 may still have stored the file: look before declaring failure.
                if APIError.wrap(error).kind == .timeout, let p = try? await api.getProject(projectID), p.hasVideo == true {
                    session.replace(p)
                } else { throw error }
            }
            sourceUploaded = true
            if file != video.fileURL { try? FileManager.default.removeItem(at: file); compressedURL = nil }
        } else {
            phase = .fetchingURL
            let project = try await api.setSourceURL(projectID, url: urlText.trimmingCharacters(in: .whitespacesAndNewlines))
            session.replace(project)
            sourceUploaded = true
        }
    }

    /// The file to upload: the original, or a transcode (reused when retrying with the same settings).
    private func prepareFile(_ video: VideoInfo) async throws -> URL {
        guard quality != .original else { return video.fileURL }
        let key = "\(quality.rawValue)-\(trimStart)-\(keptDuration)"
        if let url = compressedURL, compressedKey == key, FileManager.default.fileExists(atPath: url.path) { return url }
        phase = .compressing
        let dest = URL.temporaryDirectory.appending(path: "compressed/\(UUID().uuidString).mp4")
        let trim: ClosedRange<Double>? = isTrimmed ? trimStart...(trimStart + keptDuration) : nil
        let q = quality, src = video.fileURL, cap = cap
        _ = try await transfers.track(.compress, title: "\(q.title) transcode") { report in
            try await VideoCompressor.compress(source: src, quality: q, trim: trim, destination: dest, cap: cap) { f in
                report(Int64(f * 1000), 1000)
            }
        }
        compressedURL = dest; compressedKey = key
        return dest
    }

    func reset() {
        video = nil; urlText = ""; trimStart = 0; trimLength = nil
        phase = .idle; overCapActual = nil
        createdProjectID = nil; sourceUploaded = false
        compressedURL = nil; compressedKey = nil
    }
}
