import SwiftUI

/// Player card (screen 4): the original video with the generated frame overlaid, scrubber, transport.
struct PlayerCard: View {
    let studio: StudioModel
    @Environment(SessionModel.self) private var session
    @Environment(TransferModel.self) private var transfers
    @AppStorage("startMuted") private var startMuted = true
    @AppStorage("keepAwake") private var keepAwake = true
    @AppStorage("lookaheadSeconds") private var lookahead = 4.0

    @State private var player = PlayerController()

    private var aspect: Double {
        if let w = studio.project?.width, let h = studio.project?.height, w > 0, h > 0 { return Double(w) / Double(h) }
        return 16.0 / 9.0
    }

    var body: some View {
        Card {
            ZStack {
                Color.black
                PlayerSurface(player: player.player)
                if player.overlayEnabled, let image = player.overlay {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                        .allowsHitTesting(false)
                }
                VStack {
                    HStack {
                        if let ts = player.overlayTimestamp, player.overlayEnabled { tag("Swapped frame @ \(format(ts, precise: true))") }
                        Spacer()
                        Button { player.overlayEnabled.toggle(); player.indexChanged() } label: {
                            tag(player.overlayEnabled ? "Overlay ON" : "Overlay OFF")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Overlay")
                        .accessibilityValue(player.overlayEnabled ? "On" : "Off")
                        .accessibilityHint("Shows or hides the generated frames")
                    }
                    Spacer()
                }
                .padding(8)
            }
            .aspectRatio(aspect, contentMode: .fit)
            .clipShape(.rect(cornerRadius: 12))
            .accessibilityElement(children: .contain)

            TimelineScrubber(current: player.currentTime, duration: max(player.duration, studio.duration),
                             generated: studio.generatedRanges, bufferEnd: bufferEnd,
                             onBegin: player.beginScrub, onChange: player.scrub, onEnd: player.endScrub)
            HStack {
                Text(format(player.currentTime))
                Spacer()
                if studio.bufferAhead > 0 { Text("buffer +\(studio.bufferAhead, format: .number.precision(.fractionLength(1))) s").foregroundStyle(.vsWarn) }
                Spacer()
                Text(format(max(player.duration, studio.duration)))
            }
            .font(.caption.monospacedDigit()).foregroundStyle(.vsMuted)

            transport
            HStack {
                Button { player.muted.toggle() } label: {
                    Label(player.muted ? "Muted" : "Sound on", systemImage: player.muted ? "speaker.slash" : "speaker.wave.2")
                        .font(.caption)
                }
                .frame(minHeight: 44)
                Spacer()
                if let s = studio.rangeStart { mark("Start", s) }
                if let e = studio.rangeEnd { mark("End", e) }
            }
        }
        .task(id: "\(studio.projectID)-\(session.epoch)") { configure() }
        .onChange(of: studio.project?.videoSrc) { configure() }
        .onChange(of: studio.indexRevision) { player.indexChanged() }
        .onChange(of: player.isPlaying) { _, playing in transfers.setPlayerAwake(playing && keepAwake) }
        .onDisappear { player.pause(); transfers.setPlayerAwake(false) }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            player.memoryWarning()
        }
    }

    private var bufferEnd: Double? {
        let ahead = studio.bufferAhead
        return ahead > 0 ? player.currentTime + ahead : nil
    }

    private var transport: some View {
        HStack {
            Button("Back 5 seconds", systemImage: "gobackward.5") { player.skip(-5) }
            Spacer()
            Button("Previous frame", systemImage: "backward.frame") { player.step(-1) }
            Spacer()
            Button(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill") { player.togglePlay() }
                .font(.title2)
                .frame(width: 48, height: 48)
                .background(Color.accentColor, in: .circle)
                .foregroundStyle(.vsBackground)
            Spacer()
            Button("Next frame", systemImage: "forward.frame") { player.step(1) }
            Spacer()
            Button("Forward 5 seconds", systemImage: "goforward.5") { player.skip(5) }
        }
        .labelStyle(.iconOnly)
        .font(.title3)
        .buttonStyle(MinTargetButtonStyle())
        .foregroundStyle(.vsText)
        .padding(.top, 4)
    }

    private func mark(_ name: String, _ t: Double) -> some View {
        Text("\(name) \(format(t))").font(.caption).foregroundStyle(.vsMuted)
    }

    private func tag(_ text: String) -> some View {
        Text(text).font(.caption2)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(.black.opacity(0.55), in: .rect(cornerRadius: 6))
            .foregroundStyle(.white)
    }

    private func configure() {
        guard let project = studio.project, let c = session.clients else { return }
        player.configure(studio: studio, frames: c.frames, api: c.api, project: project,
                         lookaheadSeconds: lookahead, startMuted: startMuted)
    }

    private func format(_ t: Double, precise: Bool = false) -> String {
        if precise {
            let whole = Int(t)
            return "\(whole / 60):\(String(format: "%02d", whole % 60)).\(String(format: "%02d", Int((t - Double(whole)) * 100)))"
        }
        return Duration.seconds(t).formatted(.time(pattern: .minuteSecond))
    }
}
