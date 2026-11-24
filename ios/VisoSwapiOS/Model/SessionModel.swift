import Foundation
import Observation
import VisoSwapCore

/// The session with the selected backend: projects, faces, takes, the open project's `StudioModel`,
/// and the banner for connection-level problems. Switching backend starts a new epoch; answers that
/// arrive for an older epoch are dropped.
@MainActor @Observable
final class SessionModel {
    private(set) var backend: BackendProfile?
    private(set) var clients: BackendClients?
    private(set) var projects: [Project] = []
    private(set) var faces: [Face] = []
    private(set) var takes: [Take] = []
    private(set) var studio: StudioModel?
    private(set) var isLoading = false
    private(set) var epoch = 0
    var banner: AppBanner?
    var selectedProjectID: String? {
        didSet { if oldValue != selectedProjectID { projectSelectionChanged() } }
    }

    let store: BackendStore
    @ObservationIgnored private let socketFactory: SocketFactory

    init(store: BackendStore, socketFactory: @escaping SocketFactory = SocketFactories.live) {
        self.store = store
        self.socketFactory = socketFactory
    }

    var api: (any APIClientProtocol)? { clients?.api }

    var selectedProject: Project? { projects.first { $0.id == selectedProjectID } }

    // MARK: backend

    /// Bind to the backend selected in the store and load its data.
    func connect() async {
        guard let profile = store.selected else { reset(); return }
        await connect(to: profile)
    }

    func connect(to profile: BackendProfile) async {
        reset()
        backend = profile
        guard let c = store.clients(for: profile) else {
            banner = AppBanner(kind: .problem, message: "The URL of \(profile.name) is not valid. Fix it in Controls > Backends.")
            return
        }
        clients = c
        let mine = epoch
        AppLog.shared.log("Connecting to \(profile.name) at \(profile.urlString)")
        isLoading = true
        defer { if mine == epoch { isLoading = false } }
        await refreshAll(epoch: mine)
        guard mine == epoch else { return }
        if selectedProjectID == nil {
            let last = store.lastProject(for: profile.id)
            selectedProjectID = projects.first { $0.id == last }?.id ?? projects.first?.id
        }
    }

    private func reset() {
        epoch += 1
        studio?.close(); studio = nil
        selectedProjectID = nil
        projects = []; faces = []; takes = []
        banner = nil
        clients = nil
        backend = nil
    }

    // MARK: loading

    func refreshAll() async { await refreshAll(epoch: epoch) }

    private func refreshAll(epoch mine: Int) async {
        async let p: Void = loadProjects(epoch: mine)
        async let f: Void = loadFaces(epoch: mine)
        async let t: Void = loadTakes(epoch: mine)
        _ = await (p, f, t)
    }

    func loadProjects(epoch mine: Int? = nil) async {
        let mine = mine ?? epoch
        guard let api else { return }
        do {
            let list = try await api.listProjects().sorted { ($0.updatedAt ?? 0) > ($1.updatedAt ?? 0) }
            guard mine == epoch else { return }
            projects = list
            if let id = selectedProjectID, !list.contains(where: { $0.id == id }) { selectedProjectID = nil }
            if banner?.isConnectionLevel == true { banner = nil }
        } catch { fail(error, "Loading projects", epoch: mine) }
    }

    func loadFaces(epoch mine: Int? = nil) async {
        let mine = mine ?? epoch
        guard let api else { return }
        do {
            let list = try await api.listFaces()
            guard mine == epoch else { return }
            faces = list
        } catch { fail(error, "Loading faces", epoch: mine) }
    }

    func loadTakes(epoch mine: Int? = nil) async {
        let mine = mine ?? epoch
        guard let api else { return }
        do {
            let list = try await api.listTakes()
            guard mine == epoch else { return }
            takes = list.sorted { $0.modified > $1.modified }
        } catch { fail(error, "Loading takes", epoch: mine) }
    }

    // MARK: projects

    @discardableResult
    func createProject(name: String?) async -> Project? {
        guard let api else { return nil }
        let mine = epoch
        do {
            let p = try await api.createProject(name: name)
            guard mine == epoch else { return nil }
            projects.insert(p, at: 0)
            return p
        } catch { fail(error, "Creating the project", epoch: mine); return nil }
    }

    func deleteProject(_ id: String) async {
        guard let api else { return }
        let mine = epoch
        do {
            _ = try? await api.stopScheduler(id, force: true)
            try await api.deleteProject(id)
            guard mine == epoch else { return }
            projects.removeAll { $0.id == id }
            if selectedProjectID == id { selectedProjectID = projects.first?.id }
        } catch { fail(error, "Deleting the project", epoch: mine) }
    }

    func renameProject(_ id: String, to name: String) async {
        guard let api, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let mine = epoch
        do {
            let p = try await api.updateProject(id, ProjectPatch(name: name))
            guard mine == epoch else { return }
            replace(p)
        } catch { fail(error, "Renaming the project", epoch: mine) }
    }

    func replace(_ project: Project) {
        if let i = projects.firstIndex(where: { $0.id == project.id }) { projects[i] = project } else { projects.insert(project, at: 0) }
    }

    /// Select a project and open its studio model.
    func open(_ id: String) { selectedProjectID = id }

    private func projectSelectionChanged() {
        studio?.close(); studio = nil
        guard let id = selectedProjectID, let backend, let c = clients else { return }
        store.setLastProject(id, for: backend.id)
        let model = StudioModel(projectID: id, project: selectedProject, api: c.api, socketFactory: socketFactory,
                                report: { [weak self] banner in self?.banner = banner },
                                onProject: { [weak self] p in self?.replace(p) })
        studio = model
        Task { await model.activate() }
    }

    // MARK: faces

    /// Upload a cropped face image to the library and refresh the list. Returns the new face.
    func uploadFace(fileURL: URL, progress: TransferProgress? = nil) async -> Face? {
        guard let api else { return nil }
        let mine = epoch
        do {
            let face = try await api.uploadFace(fileURL: fileURL, progress: progress)
            guard mine == epoch else { return nil }
            faces.insert(face, at: 0)
            return face
        } catch { fail(error, "Uploading the face", epoch: mine); return nil }
    }

    /// Make `face` the source face of a project. The backend picks the target face in the video itself.
    @discardableResult
    func activate(_ face: Face, project id: String) async -> Bool {
        guard let api else { return false }
        let mine = epoch
        do {
            _ = try await api.activateFace(project: id, faceId: face.faceId)
            guard mine == epoch else { return false }
            if let p = try? await api.getProject(id), mine == epoch { replace(p); studio?.reloadAfterFaceChange(p) }
            return true
        } catch { fail(error, "Setting the face", epoch: mine); return false }
    }

    func deleteFace(_ face: Face, force: Bool = false) async -> Bool {
        guard let api else { return false }
        let mine = epoch
        do {
            try await api.deleteFace(face.faceId, force: force)
            guard mine == epoch else { return false }
            faces.removeAll { $0.faceId == face.faceId }
            return true
        } catch let e as APIError where e.status == 409 && !force {
            banner = AppBanner(kind: .problem, message: "This face is used by a project. Delete it anyway from the face's menu.")
            return false
        } catch { fail(error, "Deleting the face", epoch: mine); return false }
    }

    func deleteTake(_ take: Take) async {
        guard let api else { return }
        let mine = epoch
        do {
            try await api.deleteTake(take.name)
            guard mine == epoch else { return }
            takes.removeAll { $0.name == take.name }
        } catch { fail(error, "Deleting the take", epoch: mine) }
    }

    // MARK: errors

    func fail(_ error: Error, _ context: String, epoch mine: Int? = nil) {
        if let mine, mine != epoch { return }
        let b = AppBanner.from(error, context: context)
        AppLog.shared.log(b.message.hasPrefix(context) ? b.message : "\(context): \(b.message)", level: .warning)
        banner = b
    }
}
