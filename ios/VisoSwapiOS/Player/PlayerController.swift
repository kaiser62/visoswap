import AVFoundation
import CoreGraphics
import Foundation
import Observation
import VisoSwapCore

/// Plays the ORIGINAL video with AVPlayer and overlays the generated frame at-or-before the playhead
/// (port of MobileStudioView / the Mac `PlayerController`). Playback never waits on generation: with no
/// frame at the playhead the original shows through.
///
/// Frames are fetched by a `FrameFetcher` with 16 requests in flight and a look-ahead of about 4 s.
/// Call `stop()` when the view goes away; the time observer is not removed in `deinit`.
@MainActor @Observable
final class PlayerController {
    let player = AVPlayer()
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    private(set) var isPlaying = false
    private(set) var overlay: CGImage?
    private(set) var overlayTimestamp: Double?
    private(set) var isReady = false
    var muted = true { didSet { player.isMuted = muted } }
    var overlayEnabled = true

    @ObservationIgnored private var studio: StudioModel?
    @ObservationIgnored private var fetcher: FrameFetcher?
    @ObservationIgnored private var planner = FramePrefetchPlanner()
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var loadedURL: URL?
    @ObservationIgnored private var scrubbing = false
    @ObservationIgnored private var planned: Set<String> = []
    @ObservationIgnored private var lastWarm = Date.distantPast
    @ObservationIgnored private var loadingPath: String?
    @ObservationIgnored private var recovering = false
    @ObservationIgnored private var durationTask: Task<Void, Never>?
    @ObservationIgnored private var endTask: Task<Void, Never>?

    init() { player.isMuted = true }

    /// Point the controller at a project. Safe to call repeatedly; it reloads only when something changed.
    func configure(studio: StudioModel, frames: any APIClientProtocol, api: any APIClientProtocol,
                   project: Project, lookaheadSeconds: Double = 4, startMuted: Bool = true) {
        if self.studio !== studio {
            stop()
            self.studio = studio
            muted = startMuted
            let decoded = FramePrefetchPlanner.decodedBytes(width: project.width, height: project.height)
            planner = FramePrefetchPlanner(seconds: lookaheadSeconds, frameBytes: decoded)
            fetcher = FrameFetcher(client: frames, maxConcurrent: FramePrefetchPlanner.concurrency,
                                   memoryBudget: planner.budgetBytes, maxPixelSize: FramePrefetchPlanner.maxPixelSize)
            installObserver()
        }
        load(api.videoURL(project), cookie: api.authCookie())
    }

    /// Tear down the observer, player item and fetches. Idempotent.
    func stop() {
        if let o = timeObserver { player.removeTimeObserver(o); timeObserver = nil }
        durationTask?.cancel(); durationTask = nil
        endTask?.cancel(); endTask = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        fetcher?.clear(); fetcher = nil
        planned = []
        loadedURL = nil
        studio = nil
        overlay = nil; overlayTimestamp = nil
        isPlaying = false; isReady = false
        currentTime = 0; duration = 0
    }

    func memoryWarning() { fetcher?.clear(); planned = [] }

    private func installObserver() {
        guard timeObserver == nil else { return }
        // At the end AVPlayer stops itself and the periodic observer goes quiet, so catch it here.
        endTask = Task { [weak self] in
            for await note in NotificationCenter.default.notifications(named: .AVPlayerItemDidPlayToEndTime) {
                // Only our own item: a Takes preview ending must not flip this player's state.
                guard let self, (note.object as AnyObject?) === self.player.currentItem else { continue }
                self.isPlaying = false
                await self.studio?.playbackEnded()
            }
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
    }

    private func load(_ url: URL?, cookie: HTTPCookie?) {
        guard url != loadedURL else { return }
        loadedURL = url
        overlay = nil; overlayTimestamp = nil; currentTime = 0; duration = 0; isPlaying = false; isReady = false
        durationTask?.cancel()
        guard let url else { player.replaceCurrentItem(with: nil); return }
        // AVPlayer cannot send custom headers; the backend also accepts the key as a cookie.
        var options: [String: Any] = [:]
        if let cookie { options[AVURLAssetHTTPCookiesKey] = [cookie] }
        let asset = AVURLAsset(url: url, options: options)
        player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
        durationTask = Task { [weak self] in
            if let d = try? await asset.load(.duration), d.seconds.isFinite, !Task.isCancelled {
                self?.duration = d.seconds
                self?.isReady = true
            }
        }
    }

    // MARK: controls

    func togglePlay() {
        if player.timeControlStatus == .paused || player.rate == 0 {
            if duration > 0, currentTime >= duration - 0.1 { seek(to: 0) }
            player.play(); isPlaying = true
        } else {
            player.pause(); isPlaying = false
        }
    }

    func pause() { player.pause(); isPlaying = false }

    func seek(to t: Double) {
        let target = max(0, min(t, duration > 0 ? duration : t))
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = target
        studio?.reportPlayhead(target, seeked: true)
        updateOverlay(target, afterSeek: true)
    }

    func skip(_ delta: Double) { seek(to: currentTime + delta) }

    /// Step one generated frame (or one video frame when nothing is generated near the playhead).
    func step(_ direction: Int) {
        pause()
        let dt = studio?.frameStep ?? 1.0 / 24
        seek(to: currentTime + Double(direction) * dt)
    }

    func beginScrub() { scrubbing = true }
    func scrub(to t: Double) { currentTime = t; updateOverlay(t, afterSeek: false) }
    func endScrub(at t: Double) { scrubbing = false; seek(to: t) }

    /// Re-evaluate the overlay after the frame index changed while paused.
    func indexChanged() { updateOverlay(currentTime, afterSeek: false) }

    // MARK: per-tick work

    private func tick(_ t: Double) {
        guard t.isFinite else { return }
        isPlaying = player.rate != 0
        if !scrubbing { currentTime = t }
        studio?.reportPlayhead(t, seeked: false)
        updateOverlay(t, afterSeek: false)
    }

    private func updateOverlay(_ t: Double, afterSeek: Bool) {
        guard let studio, let fetcher else { return }
        guard overlayEnabled, let entry = studio.index.atOrBefore(t) else {
            overlay = nil; overlayTimestamp = nil
            warm(from: t, afterSeek: afterSeek)
            return
        }
        if let img = fetcher.cached(entry.url) {
            overlay = img; overlayTimestamp = entry.timestamp
        } else {
            // Miss: keep showing the previous overlay and fetch this frame ahead of the look-ahead queue.
            recover(entry, playhead: t)
        }
        warm(from: t, afterSeek: afterSeek)
    }

    /// The needed frame is not decoded yet. The fetcher's queue is FIFO, so cancel queued look-ahead
    /// first, load this frame, then re-plan the look-ahead.
    private func recover(_ entry: FrameIndexEntry, playhead: Double) {
        guard let fetcher, loadingPath != entry.url else { return }
        loadingPath = entry.url
        fetcher.cancel(Array(planned.filter { fetcher.cached($0) == nil && $0 != entry.url }))
        planned = planned.filter { fetcher.cached($0) != nil }
        Task { [weak self] in
            let image = await fetcher.load(entry.url)
            guard let self else { return }
            if self.loadingPath == entry.url { self.loadingPath = nil }
            guard let image, let studio = self.studio,
                  studio.index.atOrBefore(self.currentTime)?.url == entry.url else { return }
            self.overlay = image; self.overlayTimestamp = entry.timestamp
            self.warm(from: self.currentTime, afterSeek: true)
        }
    }

    /// Keep the look-ahead window fetching. Re-planned at most every 250 ms during playback, at once after a seek.
    private func warm(from t: Double, afterSeek: Bool) {
        guard let studio, let fetcher else { return }
        let now = Date.now
        if !afterSeek, now.timeIntervalSince(lastWarm) < 0.25 { return }
        lastWarm = now
        let plan = planner.plan(index: studio.index, playhead: t, frameStep: studio.frameStep)
        let urls = plan.map(\.url)
        if afterSeek {
            // The window moved: drop stale queued fetches so they do not delay the new window.
            fetcher.cancel(Array(planned.subtracting(urls).filter { fetcher.cached($0) == nil }))
        }
        planned = Set(urls)
        // The fetcher skips cached frames and shares fetches already in flight.
        fetcher.prefetch(urls)
    }
}
