import AVFoundation
import AppKit
import VisoSwapCore

/// Plays the ORIGINAL video and overlays the generated frame at-or-before the
/// playhead (port of MobileStudioView). Playback never waits on generation:
/// no frame at the playhead means the original shows through.
@MainActor
final class PlayerController: ObservableObject {
    let player = AVPlayer()
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var isPlaying = false
    @Published var overlay: NSImage?
    @Published var muted = true { didSet { player.isMuted = muted } }

    weak var model: AppModel?
    private var observer: Any?
    private var loadedURL: URL?
    private var lastReport = Date.distantPast
    private var scrubbing = false
    private let prefetchCount = 24
    private let reportInterval: TimeInterval = 0.5

    init() {
        player.isMuted = true
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
    }

    deinit { if let o = observer { player.removeTimeObserver(o) } }

    func load(_ url: URL?) {
        guard url != loadedURL else { return }
        loadedURL = url
        overlay = nil; currentTime = 0; duration = 0; isPlaying = false
        guard let url else { player.replaceCurrentItem(with: nil); return }
        // AVPlayer cannot send custom headers; the backend also accepts the key as a cookie.
        var options: [String: Any] = [:]
        if let cookie = model?.client.authCookie() { options[AVURLAssetHTTPCookiesKey] = [cookie] }
        let item = AVPlayerItem(asset: AVURLAsset(url: url, options: options))
        player.replaceCurrentItem(with: item)
        Task {
            if let d = try? await item.asset.load(.duration), d.seconds.isFinite { duration = d.seconds }
        }
    }

    func togglePlay() {
        if player.timeControlStatus == .paused || player.rate == 0 { player.play(); isPlaying = true; model?.previewImage = nil }
        else { player.pause(); isPlaying = false }
    }

    func seek(to t: Double, report: Bool = true) {
        let target = max(0, min(t, duration > 0 ? duration : t))
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = target
        model?.playhead = target
        updateOverlay(target)
        if report { reportPlayback(target, seeked: true) }
    }

    func skip(_ delta: Double) { seek(to: currentTime + delta) }
    func beginScrub() { scrubbing = true }
    func endScrub(at t: Double) { scrubbing = false; seek(to: t) }

    /// Refresh the overlay after the index changes while paused.
    func indexChanged() { updateOverlay(currentTime) }

    private func tick(_ t: Double) {
        guard t.isFinite else { return }
        isPlaying = player.rate != 0
        if !scrubbing { currentTime = t }
        model?.playhead = t
        updateOverlay(t)
        reportPlayback(t, seeked: false, throttled: true)
    }

    private func updateOverlay(_ t: Double) {
        guard let model else { return }
        guard let entry = model.index.atOrBefore(t) else { overlay = nil; return }
        if let img = model.images.image(for: entry.url) {
            overlay = img
        } else {
            model.images.load(entry.url, client: model.client) { [weak self] img in
                // Only adopt if it is still the right frame for the playhead.
                guard let self, let img, let m = self.model,
                      m.index.atOrBefore(self.currentTime)?.url == entry.url else { return }
                self.overlay = img
            }
        }
        model.images.prefetch(model.index.after(t, count: prefetchCount).map(\.url), client: model.client)
    }

    private func reportPlayback(_ t: Double, seeked: Bool, throttled: Bool = false) {
        guard let model, let id = model.selectedProjectID else { return }
        let now = Date()
        if throttled && now.timeIntervalSince(lastReport) < reportInterval { return }
        lastReport = now
        let client = model.client
        Task { _ = try? await client.reportPlayback(id, currentTime: t, seeked: seeked) }
    }
}
