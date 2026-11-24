import Foundation
import Observation
import VisoSwapCore

/// State and run control for one open project: frame index, counts, the live socket with a poll
/// fallback, and start/stop. Port of `AppModel` (Mac) scoped to a single project.
///
/// Every awaited write checks `isClosed`, so a late answer for a project or backend the user has
/// already left cannot touch current state.
@MainActor @Observable
final class StudioModel {
    let projectID: String
    private(set) var project: Project?
    private(set) var index = FrameIndex()
    /// Bumped whenever `index` changes, so views can react without comparing indexes.
    private(set) var indexRevision = 0
    private(set) var generatedRanges: [ClosedRange<Double>] = []
    private(set) var counts: GenerationCounts = .zero
    private(set) var status: GenerationStatus?
    private(set) var running = false
    private(set) var socketState: ProjectSocket.State = .connecting
    private(set) var isStarting = false
    private(set) var throughput: Double?
    private(set) var failedMessage: String?
    private(set) var projectGone = false

    var mode: RunMode = .live
    @ObservationIgnored private var stopWhenDrained = false
    var rangeStart: Double?
    var rangeEnd: Double?
    /// Latest playhead, kept current by the player; seeds the scheduler window on Start.
    var playhead: Double = 0
    var notice: String?

    @ObservationIgnored private let api: any APIClientProtocol
    @ObservationIgnored private let socketFactory: SocketFactory
    @ObservationIgnored private let report: @MainActor (AppBanner) -> Void
    @ObservationIgnored private let onProject: @MainActor (Project) -> Void
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private var socket: (any ProjectSocketing)?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var isClosed = false
    @ObservationIgnored private var completionTimes: [Date] = []
    @ObservationIgnored private var lastPlaybackReport = Date.distantPast
    @ObservationIgnored static let playbackThrottle: TimeInterval = 0.5

    init(projectID: String, project: Project?, api: any APIClientProtocol, socketFactory: @escaping SocketFactory,
         pollInterval: Duration = .seconds(3), now: @escaping @Sendable () -> Date = { .now },
         report: @escaping @MainActor (AppBanner) -> Void, onProject: @escaping @MainActor (Project) -> Void = { _ in }) {
        self.projectID = projectID
        self.project = project
        self.api = api
        self.socketFactory = socketFactory
        self.pollInterval = pollInterval
        self.now = now
        self.report = report
        self.onProject = onProject
        mode = RunMode(backendMode: project?.generationMode)
    }

    // MARK: derived

    /// Spacing of generated frames in seconds; frames further apart than 2.5x this are a gap.
    var frameStep: Double {
        if let s = project?.effectiveInterval, s > 0 { return s }
        if let f = project?.fps, f > 0 { return 1 / f }
        return 1.0 / 24
    }

    var bufferAhead: Double { index.bufferAhead(from: playhead, maxGap: frameStep * 2.5) }
    var bufferTarget: Double { project?.streamBuffer ?? 15 }

    /// Completed share of all frames, 0...1.
    var coverage: Double {
        let total = counts.pending + counts.processing + counts.completed + counts.failed + counts.cancelled
        return total > 0 ? Double(counts.completed) / Double(total) : 0
    }

    var duration: Double { project?.duration ?? 0 }

    // MARK: lifecycle

    /// Open the socket and load everything. Safe to call again after `suspend()`.
    func activate() async {
        guard !isClosed else { return }
        openSocket()
        await reloadProject()
        await reloadIndex()
        await refreshStatus()
    }

    /// App went to the background: drop the socket and poll loop (they would die anyway).
    func suspend() {
        socket?.stop(); socket = nil
        pollTask?.cancel(); pollTask = nil
    }

    func close() {
        isClosed = true
        suspend()
    }

    private func openSocket() {
        socket?.stop()
        socketState = .connecting
        let handlers = SocketHandlers(
            onOpen: { [weak self] in Task { @MainActor in await self?.socketOpened() } },
            onEvent: { [weak self] ev in Task { @MainActor in self?.handle(ev) } },
            onState: { [weak self] st in Task { @MainActor in self?.socketStateChanged(st) } })
        let s = socketFactory(api.webSocketRequest(projectId: projectID), handlers)
        socket = s
        s.start()
    }

    private func socketOpened() async {
        guard !isClosed else { return }
        // The socket is advisory: after every (re)connect refetch the truth.
        await reloadIndex()
        await refreshStatus()
    }

    func socketStateChanged(_ state: ProjectSocket.State) {
        guard !isClosed else { return }
        socketState = state
        switch state {
        case .connected:
            pollTask?.cancel(); pollTask = nil
        case .connecting, .disconnected:
            startPolling()
        case .rejected(let status):
            AppLog.shared.log("Socket handshake rejected (HTTP \(status)); classifying with GET project")
            Task { await classifyRejection() }
        }
    }

    /// A refused handshake is ambiguous (wrong key, or the project no longer exists): one GET decides.
    func classifyRejection() async {
        do {
            let p = try await api.getProject(projectID)
            guard !isClosed else { return }
            project = p
            // The project exists and the key works: live updates are unavailable, keep polling.
            AppLog.shared.log("Socket refused but project reads fine; polling", level: .warning)
            startPolling()
        } catch {
            guard !isClosed else { return }
            let api = APIError.wrap(error)
            if api.kind == .unauthorized {
                report(AppBanner.from(api, context: "Live updates"))
            } else if api.status == 404 {
                projectGone = true
                report(AppBanner.from(api, context: "Live updates", projectScoped: true))
            } else {
                report(AppBanner.from(api, context: "Live updates"))
                startPolling()
            }
        }
    }

    private func startPolling() {
        guard pollTask == nil, !isClosed, !projectGone else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                try? await Task.sleep(for: self.pollInterval)
                if Task.isCancelled || self.isClosed { return }
                await self.refreshStatus()
                if self.running { await self.reloadIndex() }
            }
        }
    }

    /// The project record changed outside this model (e.g. a face was activated).
    func reloadAfterFaceChange(_ p: Project) {
        guard !isClosed else { return }
        project = p
        indexChanged()
    }

    // MARK: loading

    func reloadProject() async {
        do {
            let p = try await api.getProject(projectID)
            guard !isClosed else { return }
            project = p
            onProject(p)
            if p.generationMode != nil, !running { mode = mode == .export ? .export : RunMode(backendMode: p.generationMode) }
        } catch { fail(error, "Refreshing project") }
    }

    func reloadIndex() async {
        guard let r = try? await api.listFrames(projectID), !isClosed else { return }
        index = FrameIndex(response: r)
        indexChanged()
    }

    func refreshStatus() async {
        do {
            let s = try await api.status(projectID)
            guard !isClosed else { return }
            apply(s)
        } catch {
            fail(error, "Reading status")
        }
    }

    private func apply(_ s: GenerationStatus) {
        status = s
        counts = s.counts
        running = s.running
    }

    private func indexChanged() {
        indexRevision += 1
        generatedRanges = index.coverageRanges(maxGap: frameStep * 2.5)
    }

    // MARK: socket events

    func handle(_ ev: SocketEvent) {
        guard !isClosed else { return }
        switch ev {
        case .hello(let r, let c): running = r; counts = c
        case .queueUpdated(let c): counts = c; Task { await stopIfDrained() }
        case .schedulerStarted: running = true; Task { await refreshStatus() }
        case .schedulerStopped: running = false; Task { await refreshStatus(); await reloadIndex() }
        case .generationCompleted(let t, let path, _):
            if let path { index.upsert(FrameIndexEntry(timestamp: t, url: path)); indexChanged() }
            noteCompletion()
        case .generationFailed(_, let err): failedMessage = err
        case .generationStarted, .seekReprioritized, .ping: break
        }
    }

    private func noteCompletion() {
        let t = now()
        completionTimes.append(t)
        completionTimes.removeAll { t.timeIntervalSince($0) > 10 }
        if completionTimes.count >= 2, let first = completionTimes.first, t > first {
            throughput = Double(completionTimes.count - 1) / t.timeIntervalSince(first)
        }
    }

    // MARK: run control

    /// Build the scheduler request for the current mode and marks; nil with `notice` set when invalid.
    func makeStartRequest() -> SchedulerStartRequest? {
        switch mode {
        case .export:
            switch (rangeStart, rangeEnd) {
            case (nil, nil):
                return SchedulerStartRequest(fullVideo: true, currentTime: playhead)
            case (let s?, let e?):
                guard e > s else { notice = "End mark must come after the start mark."; return nil }
                return SchedulerStartRequest(fullVideo: false, currentTime: playhead, rangeStart: s, rangeDuration: e - s)
            default:
                notice = "Export needs both a start and an end mark."
                return nil
            }
        case .live, .interval:
            return SchedulerStartRequest(currentTime: playhead, generationMode: mode.backendMode)
        }
    }

    func startRun() async {
        guard !isStarting, let req = makeStartRequest() else { return }
        isStarting = true
        notice = nil
        defer { isStarting = false }
        index = FrameIndex(); indexChanged()
        completionTimes = []; throughput = nil
        do {
            let s = try await api.startScheduler(projectID, req)
            guard !isClosed else { return }
            apply(s)
            AppLog.shared.log("Run started on \(projectID) (\(mode.rawValue))")
        } catch {
            guard !isClosed else { return }
            let e = APIError.wrap(error)
            if e.kind == .timeout {
                // 524 / local timeout: the start may have gone through. Re-read before calling it a failure.
                await refreshStatus()
                if running { return }
            }
            fail(e, "Starting the run")
        }
    }

    /// Playback reached the end of the video. A live run has nothing left to feed, so it stops as soon as
    /// the queue is empty (now, or when the last in-flight frame finishes) instead of showing Live until tapped.
    func playbackEnded() async {
        guard running, mode == .live else { return }
        stopWhenDrained = true
        await stopIfDrained()
    }

    private func stopIfDrained() async {
        guard stopWhenDrained, running, counts.pending == 0, counts.processing == 0 else { return }
        stopWhenDrained = false
        await stopRun()
    }

    func stopRun(force: Bool = false) async {
        do {
            let s = try await api.stopScheduler(projectID, force: force)
            guard !isClosed else { return }
            apply(s)
        } catch {
            if APIError.wrap(error).kind == .timeout { await refreshStatus(); if !running { return } }
            fail(error, "Stopping the run")
        }
    }

    func retryFailed() async {
        do { try await api.retryFailed(projectID); await refreshStatus() } catch { fail(error, "Re-queueing failed frames") }
    }

    func selectMode(_ m: RunMode) async {
        mode = m
        guard let backend = m.backendMode else { return }
        do {
            let p = try await api.updateProject(projectID, ProjectPatch(generationMode: backend))
            guard !isClosed else { return }
            project = p; onProject(p)
        } catch { fail(error, "Saving the mode") }
    }

    /// Tell the backend where the playhead is, at most every 500 ms unless `seeked`.
    func reportPlayhead(_ t: Double, seeked: Bool) {
        playhead = t
        stopWhenDrained = false
        let at = now()
        if !seeked && at.timeIntervalSince(lastPlaybackReport) < Self.playbackThrottle { return }
        lastPlaybackReport = at
        let api = api
        Task { _ = try? await api.reportPlayback(projectID, currentTime: t, seeked: seeked) }
    }

    // MARK: errors

    private func fail(_ error: Error, _ context: String) {
        guard !isClosed else { return }
        let banner = AppBanner.from(error, context: context, projectScoped: true)
        if banner.kind == .projectGone { projectGone = true }
        AppLog.shared.log("\(context): \(banner.message)", level: .warning)
        report(banner)
    }
}
