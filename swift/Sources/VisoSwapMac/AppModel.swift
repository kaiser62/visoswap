import SwiftUI
import AppKit
import VisoSwapCore

enum RunMode: String, CaseIterable, Identifiable {
    case live = "Stream-Live", interval = "Interval", export = "Export"
    var id: String { rawValue }
}

@MainActor
final class AppModel: ObservableObject {
    // Connection
    @Published var serverURLString: String {
        didSet { UserDefaults.standard.set(serverURLString, forKey: "serverURL") }
    }
    /// Access key (X-VisoSwap-Key). `VISOSWAP_KEY` in the environment wins over the saved value.
    @Published var apiKey: String {
        didSet { UserDefaults.standard.set(apiKey, forKey: "apiKey") }
    }
    @Published private(set) var client: APIClient
    @Published var connected: Bool?

    // Data
    @Published var projects: [Project] = []
    @Published var selectedProjectID: String? { didSet { if oldValue != selectedProjectID { Task { await self.projectChanged() } } } }
    @Published var project: Project?
    @Published var index = FrameIndex()
    @Published var status: GenerationStatus?
    @Published var counts: GenerationCounts = .zero
    @Published var running = false
    @Published var faces: [Face] = []
    @Published var takes: [Take] = []
    @Published var jobs: [ComposeJob] = []

    // UI state
    @Published var mode: RunMode = .live
    @Published var rangeStart: Double?
    @Published var rangeEnd: Double?
    @Published var previewImage: NSImage?
    @Published var notice: String?
    @Published var busy = false

    let images = ImageCache()
    /// Latest playhead, kept current by the player so Start seeds the scheduler window.
    var playhead: Double = 0
    private var socket: ProjectSocket?

    init() {
        let s = ProcessInfo.processInfo.environment["VISOSWAP_URL"] ?? UserDefaults.standard.string(forKey: "serverURL") ?? "http://127.0.0.1:8000"
        serverURLString = s
        let key = ProcessInfo.processInfo.environment["VISOSWAP_KEY"] ?? UserDefaults.standard.string(forKey: "apiKey") ?? ""
        apiKey = key
        client = APIClient(baseURL: URL(string: s) ?? URL(string: "http://127.0.0.1:8000")!, apiKey: key)
        Self.installCookie(client)
    }

    /// AsyncImage and other URLSession.shared loaders cannot send the key header; give them the cookie.
    private static func installCookie(_ client: APIClient) {
        guard let cookie = client.authCookie() else { return }
        HTTPCookieStorage.shared.setCookie(cookie)
    }

    // MARK: connection

    func applyServerURL() async {
        guard let url = URL(string: serverURLString.trimmingCharacters(in: .whitespaces)), url.scheme != nil else {
            notice = "Invalid server URL"; return
        }
        client = APIClient(baseURL: url, apiKey: apiKey)
        Self.installCookie(client)
        images.clear()
        await connect()
    }

    func connect() async {
        do {
            connected = try await client.health()
            notice = nil
            await refreshAll()
        } catch {
            connected = false
            notice = "Cannot reach \(client.baseURL.absoluteString): \(error.localizedDescription)"
        }
    }

    func refreshAll() async {
        await refreshProjects()
        await refreshFaces()
        await refreshTakes()
        await refreshJobs()
    }

    func fail(_ error: Error, _ context: String) { notice = "\(context): \(error.localizedDescription)" }

    // MARK: projects

    func refreshProjects() async {
        do {
            projects = try await client.listProjects().sorted { ($0.updatedAt ?? 0) > ($1.updatedAt ?? 0) }
            if selectedProjectID == nil || !projects.contains(where: { $0.id == selectedProjectID }) {
                selectedProjectID = projects.first?.id
            }
        } catch { fail(error, "Loading projects") }
    }

    func createProject() async {
        do {
            let p = try await client.createProject()
            await refreshProjects()
            selectedProjectID = p.id
        } catch { fail(error, "Creating project") }
    }

    func deleteProject(_ id: String) async {
        do {
            _ = try? await client.stopScheduler(id, force: true)
            try await client.deleteProject(id)
            if selectedProjectID == id { selectedProjectID = nil }
            await refreshProjects()
        } catch { fail(error, "Deleting project") }
    }

    private func projectChanged() async {
        socket?.stop(); socket = nil
        images.clear()
        index = FrameIndex(); status = nil; counts = .zero; running = false
        previewImage = nil; rangeStart = nil; rangeEnd = nil
        guard let id = selectedProjectID else { project = nil; return }
        project = projects.first { $0.id == id }
        await reloadProject()
        await reloadIndex()
        await refreshStatus()
        if let m = project?.generationMode { mode = (m == "interval") ? .interval : .live }
        let s = ProjectSocket(request: client.webSocketRequest(projectId: id),
                              onOpen: { [weak self] in Task { @MainActor in await self?.reloadIndex() } },
                              onEvent: { [weak self] ev in Task { @MainActor in self?.handle(ev, project: id) } })
        socket = s
        s.start()
    }

    func reloadProject() async {
        guard let id = selectedProjectID else { return }
        do {
            let p = try await client.getProject(id)
            project = p
            if let i = projects.firstIndex(where: { $0.id == id }) { projects[i] = p }
        } catch { fail(error, "Refreshing project") }
    }

    func reloadIndex() async {
        guard let id = selectedProjectID else { return }
        if let r = try? await client.listFrames(id), id == selectedProjectID { index = FrameIndex(response: r) }
    }

    func refreshStatus() async {
        guard let id = selectedProjectID else { return }
        if let s = try? await client.status(id), id == selectedProjectID {
            status = s; counts = s.counts; running = s.running
        }
    }

    private func handle(_ ev: SocketEvent, project id: String) {
        guard id == selectedProjectID else { return }
        switch ev {
        case .hello(let r, let c): running = r; counts = c
        case .queueUpdated(let c): counts = c
        case .schedulerStarted: running = true; Task { await refreshStatus() }
        case .schedulerStopped: running = false; Task { await refreshStatus(); await reloadIndex() }
        case .generationCompleted(let t, let path, _):
            if let path { index.upsert(FrameIndexEntry(timestamp: t, url: path)) }
        case .generationFailed(_, let err): notice = "Frame failed: \(err)"
        case .generationStarted, .seekReprioritized, .ping: break
        }
    }

    // MARK: project edits

    func uploadVideo(_ url: URL) async {
        guard let id = selectedProjectID else { return }
        busy = true; defer { busy = false }
        do {
            let p = try await client.uploadSource(id, fileURL: url)
            project = p
            await refreshProjects()
            notice = "Video uploaded."
        } catch { fail(error, "Upload failed") }
    }

    func setVideoURL(_ url: String) async {
        guard let id = selectedProjectID else { return }
        busy = true; defer { busy = false }
        do { project = try await client.setSourceURL(id, url: url); await refreshProjects() }
        catch { fail(error, "Loading URL") }
    }

    func patch(_ p: ProjectPatch) async {
        guard let id = selectedProjectID else { return }
        do { project = try await client.updateProject(id, p) } catch { fail(error, "Saving settings") }
    }

    func selectMode(_ m: RunMode) {
        mode = m
        if m != .export { Task { await patch(ProjectPatch(generationMode: m == .live ? "stream" : "interval")) } }
    }

    // MARK: runs

    func startRun() async {
        guard let id = selectedProjectID else { return }
        let req: SchedulerStartRequest
        if mode == .export {
            switch (rangeStart, rangeEnd) {
            case (nil, nil): req = SchedulerStartRequest(fullVideo: true, currentTime: playhead)
            case (let s?, let e?):
                guard e > s else { notice = "End mark must come after the start mark."; return }
                req = SchedulerStartRequest(fullVideo: false, currentTime: playhead, rangeStart: s, rangeDuration: e - s)
            default: notice = "Export needs both a start and an end mark."; return
            }
        } else {
            req = SchedulerStartRequest(currentTime: playhead, generationMode: mode == .live ? "stream" : "interval")
        }
        do {
            previewImage = nil
            index = FrameIndex(); images.clear()
            let s = try await client.startScheduler(id, req)
            status = s; counts = s.counts; running = s.running
        } catch { fail(error, "Starting the run failed") }
    }

    func stopRun(force: Bool = false) async {
        guard let id = selectedProjectID else { return }
        do { let s = try await client.stopScheduler(id, force: force); status = s; counts = s.counts; running = s.running }
        catch { fail(error, "Stopping the run failed") }
    }

    func retryFailed() async {
        guard let id = selectedProjectID else { return }
        try? await client.retryFailed(id); await refreshStatus()
    }

    func renderPreview(at t: Double) async {
        guard let id = selectedProjectID else { return }
        busy = true; defer { busy = false }
        do {
            let r = try await client.renderPreview(id, at: t)
            let data = try await client.fetchData(r.url + "?t=\(Date().timeIntervalSince1970)")
            previewImage = NSImage(data: data)
        } catch { fail(error, "Preview failed") }
    }

    // MARK: faces / takes / compose

    func refreshFaces() async { do { faces = try await client.listFaces() } catch { fail(error, "Loading faces") } }

    func uploadFace(_ url: URL) async {
        do { _ = try await client.uploadFace(fileURL: url); await refreshFaces() } catch { fail(error, "Face upload failed") }
    }

    func activate(_ face: Face) async {
        guard let id = selectedProjectID else { notice = "Create or select a project first."; return }
        do { _ = try await client.activateFace(project: id, faceId: face.faceId); await reloadProject(); notice = "Face set for this project." }
        catch { fail(error, "Setting face failed") }
    }

    func deleteFace(_ face: Face, force: Bool) async {
        do { try await client.deleteFace(face.faceId, force: force); await refreshFaces(); await reloadProject() }
        catch let e as APIError where e.status == 409 && !force { notice = "Face is in use by a project: \(e.message). Use Force Delete." }
        catch { fail(error, "Deleting face") }
    }

    func refreshTakes() async { do { takes = try await client.listTakes() } catch { fail(error, "Loading takes") } }
    func deleteTake(_ t: Take) async { do { try await client.deleteTake(t.name); await refreshTakes() } catch { fail(error, "Deleting take") } }

    func refreshJobs() async { if let j = try? await client.listComposeJobs() { jobs = j } }
    func compose() async {
        guard let id = selectedProjectID else { return }
        do { _ = try await client.compose(id); await refreshJobs() } catch { fail(error, "Compose failed") }
    }
    func cancelJob(_ j: ComposeJob) async { _ = try? await client.cancelComposeJob(j.id); await refreshJobs() }
    func forgetJob(_ j: ComposeJob) async { try? await client.forgetComposeJob(j.id); await refreshJobs() }
}
