import SwiftUI
import AVFoundation
import AppKit
import UniformTypeIdentifiers
import VisoSwapCore

/// AVPlayerLayer host with no built-in controls (the overlay sits above it).
struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> LayerView { let v = LayerView(); v.playerLayer.player = player; return v }
    func updateNSView(_ v: LayerView, context: Context) { v.playerLayer.player = player }
    final class LayerView: NSView {
        let playerLayer = AVPlayerLayer()
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            playerLayer.videoGravity = .resizeAspect
            layer = playerLayer
        }
        required init?(coder: NSCoder) { fatalError() }
    }
}

struct StudioView: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var player = PlayerController()
    @State private var scrub: Double = 0
    @State private var scrubbing = false
    @State private var urlText = ""
    @State private var intervalText = ""

    var body: some View {
        if model.selectedProjectID == nil {
            ContentUnavailable(title: "No project", detail: "Create a project with “New” in the sidebar.")
        } else {
            ScrollView {
                VStack(spacing: 12) {
                    playerArea
                    transport
                    runPanel
                    sourcePanel
                }
                .padding(12)
            }
            .onAppear { player.model = model; player.load(model.project.flatMap { model.client.videoURL($0) }) }
            .onChange(of: model.project?.videoSrc) { _ in player.load(model.project.flatMap { model.client.videoURL($0) }) }
            .onChange(of: model.selectedProjectID) { _ in player.load(model.project.flatMap { model.client.videoURL($0) }) }
            .onChange(of: model.index.count) { _ in player.indexChanged() }
            .onChange(of: model.project?.interval) { v in if let v { intervalText = String(v) } }
        }
    }

    private var shown: NSImage? { model.previewImage ?? player.overlay }

    private var playerArea: some View {
        ZStack {
            Color.black
            if model.project?.videoSrc != nil {
                PlayerLayerView(player: player.player)
                if let img = shown {
                    Image(nsImage: img).resizable().scaledToFit()
                }
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "film").font(.largeTitle)
                    Text("No video yet — add one below").font(.callout)
                }.foregroundStyle(.secondary)
            }
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(alignment: .topLeading) {
            HStack(spacing: 6) {
                badge(shown != nil ? "SWAPPED" : "ORIGINAL", shown != nil ? .green : .gray)
                if model.running { badge("GENERATING", .orange) }
            }.padding(8)
        }
    }

    private func badge(_ t: String, _ c: Color) -> some View {
        Text(t).font(.system(size: 10, weight: .bold)).padding(.horizontal, 6).padding(.vertical, 2)
            .background(c.opacity(0.85), in: Capsule()).foregroundStyle(.white)
    }

    private var transport: some View {
        HStack(spacing: 10) {
            Button { player.togglePlay() } label: { Image(systemName: player.isPlaying ? "pause.fill" : "play.fill") }
                .keyboardShortcut(.space, modifiers: [])
            Button { player.skip(-5) } label: { Image(systemName: "gobackward.5") }
            Button { player.skip(5) } label: { Image(systemName: "goforward.5") }
            Text(formatTime(scrubbing ? scrub : player.currentTime)).monospacedDigit().font(.caption)
            Slider(value: Binding(get: { scrubbing ? scrub : player.currentTime },
                                  set: { scrub = $0 }),
                   in: 0...max(player.duration, 0.1),
                   onEditingChanged: { editing in
                       if editing { scrub = player.currentTime; scrubbing = true; player.beginScrub() }
                       else { scrubbing = false; player.endScrub(at: scrub) }
                   })
            Text(formatTime(player.duration)).monospacedDigit().font(.caption)
            Button { player.muted.toggle() } label: { Image(systemName: player.muted ? "speaker.slash" : "speaker.wave.2") }
        }
        .disabled(model.project?.videoSrc == nil)
    }

    private var runPanel: some View {
        GroupBox("Generation") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Picker("Mode", selection: Binding(get: { model.mode }, set: { model.selectMode($0) })) {
                        ForEach(RunMode.allCases) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).frame(maxWidth: 360)
                    Spacer()
                    Picker("Scale", selection: Binding(get: { model.project?.processingScale ?? 1.0 },
                                                        set: { v in Task { await model.patch(ProjectPatch(processingScale: v)) } })) {
                        Text("50%").tag(0.5); Text("75%").tag(0.75); Text("100%").tag(1.0)
                    }.pickerStyle(.menu).frame(width: 130)
                }
                if model.mode == .interval {
                    HStack {
                        Text("Interval (s)")
                        TextField("5", text: $intervalText).frame(width: 60).onSubmit {
                            if let v = Double(intervalText), v > 0 { Task { await model.patch(ProjectPatch(interval: v)) } }
                        }
                    }
                }
                if model.mode == .export {
                    HStack {
                        Button("Set start (\(model.rangeStart.map(formatTime) ?? "—"))") { model.rangeStart = player.currentTime }
                        Button("Set end (\(model.rangeEnd.map(formatTime) ?? "—"))") { model.rangeEnd = player.currentTime }
                        Button("Clear") { model.rangeStart = nil; model.rangeEnd = nil }
                        Text("No marks = whole video").font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    if model.running {
                        Button(role: .destructive) { Task { await model.stopRun() } } label: { Label("Stop", systemImage: "stop.fill") }
                        Button("Force stop") { Task { await model.stopRun(force: true) } }
                    } else {
                        Button { Task { await model.startRun() } } label: { Label("Start", systemImage: "bolt.fill") }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.project?.videoSrc == nil || model.project?.sourceFaceId == nil)
                    }
                    Button { Task { await model.renderPreview(at: player.currentTime) } } label: { Label("Preview frame", systemImage: "eye") }
                        .disabled(model.project?.videoSrc == nil || model.project?.sourceFaceId == nil || model.busy)
                    if model.previewImage != nil { Button("Clear preview") { model.previewImage = nil } }
                    Spacer()
                    if model.project?.sourceFaceId == nil { Text("Pick a face in the Faces tab").font(.caption).foregroundStyle(.orange) }
                }
                statusLine
            }.padding(6)
        }
    }

    private var statusLine: some View {
        let c = model.counts
        let total = c.pending + c.processing + c.completed + c.failed
        return VStack(alignment: .leading, spacing: 4) {
            if total > 0 { ProgressView(value: Double(c.completed), total: Double(max(total, 1))) }
            HStack(spacing: 14) {
                Text("done \(c.completed)"); Text("queued \(c.pending)"); Text("running \(c.processing)")
                if c.failed > 0 { Text("failed \(c.failed)").foregroundStyle(.red); Button("Retry") { Task { await model.retryFailed() } }.buttonStyle(.borderless) }
                if let avg = model.status?.averageDuration { Text(String(format: "%.2fs/frame", avg)) }
                Spacer()
            }.font(.caption).foregroundStyle(.secondary)
        }
    }

    private var sourcePanel: some View {
        GroupBox("Source video") {
            HStack {
                Button { pickVideo() } label: { Label("Choose file…", systemImage: "folder") }.disabled(model.busy)
                TextField("or paste a video URL", text: $urlText).textFieldStyle(.roundedBorder)
                Button("Load") { let u = urlText; urlText = ""; Task { await model.setVideoURL(u) } }
                    .disabled(urlText.trimmingCharacters(in: .whitespaces).isEmpty || model.busy)
                if model.busy { ProgressView().controlSize(.small) }
            }.padding(6)
        }
    }

    private func pickVideo() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.movie, .video, .mpeg4Movie, .quickTimeMovie]
        p.allowsMultipleSelection = false
        if p.runModal() == .OK, let u = p.url { Task { await model.uploadVideo(u) } }
    }
}

struct ContentUnavailable: View {
    let title: String; let detail: String
    var body: some View {
        VStack(spacing: 6) { Text(title).font(.title3.bold()); Text(detail).foregroundStyle(.secondary) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
