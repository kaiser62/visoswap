import AVKit
import SwiftUI
import VisoSwapCore

/// "Active Recording" card: size and completeness of the project's output, download progress,
/// local preview, Save to Photos and Share.
struct ActiveRecordingCard: View {
    let studio: StudioModel
    let results: ResultsModel
    @Environment(TransferModel.self) private var transfers
    @State private var previewPlayer: AVPlayer?

    private var key: String { ResultsModel.recordingKey(studio.projectID) }
    private var recording: RecordingInfo? { studio.status?.recording }
    private var local: URL? {
        guard let recording else { return nil }
        return results.local(key, matching: ResultsModel.signature(recording))
    }
    private var canDownload: Bool { (recording?.available ?? false) && !studio.running }

    var body: some View {
        Card("Active Recording") {
            if let recording, recording.available {
                row("Recorded Size:", recording.bytes.formatted(.byteCount(style: .file)))
                HStack {
                    Text("Status:")
                    Spacer()
                    Text(recording.complete ? "Complete" : "Partial").fontWeight(.bold)
                        .foregroundStyle(recording.complete ? .vsGood : .vsWarn)
                }
                .font(.footnote)
                if !recording.complete {
                    Text("This run did not finish. The download is a partial video of what was generated.")
                        .font(.caption).foregroundStyle(.vsMuted)
                }
            } else {
                Text("No recording yet. Start a run in Studio; Export keeps a recording you can download.")
                    .font(.footnote).foregroundStyle(.vsMuted)
            }
            if studio.running {
                Text("A run is in progress. Stop it to download the recording.").font(.caption).foregroundStyle(.vsWarn)
            }
            if let local {
                preview(local)
                // Side by side while the labels fit on one line, stacked at large text sizes.
                ViewThatFits(in: .horizontal) {
                    saveAndShare(local, layout: HStackLayout(spacing: 8))
                    saveAndShare(local, layout: VStackLayout(spacing: 8))
                }
                .controlSize(.large)
                if let problem = results.photosProblem { PhotosAccessNotice(access: problem) }
                Text("Downloaded to phone · \((local.fileSize).formatted(.byteCount(style: .file)))")
                    .font(.caption).foregroundStyle(.vsMuted)
            } else if let project = studio.project, let status = studio.status {
                Button {
                    Task { await results.downloadRecording(project: project, status: status) }
                } label: {
                    HStack {
                        Label(results.downloading.contains(key) ? "Downloading..." : "Download", systemImage: "arrow.down.circle")
                        if results.downloading.contains(key) { ProgressView() }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(!canDownload || results.downloading.contains(key))
            }
        }
        .task { await studio.refreshStatus() }
    }

    private func saveAndShare<L: Layout>(_ local: URL, layout: L) -> some View {
        layout {
            Button {
                Task { await results.saveToPhotos(key) }
            } label: {
                Label(results.savedToPhotos.contains(key) ? "Saved" : "Save to Photos", systemImage: "square.and.arrow.down")
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            ShareLink(item: local) { Label("Share", systemImage: "square.and.arrow.up").lineLimit(1).frame(maxWidth: .infinity) }
                .buttonStyle(.bordered)
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack { Text(title); Spacer(); Text(value).fontWeight(.bold) }.font(.footnote)
    }

    @ViewBuilder
    private func preview(_ url: URL) -> some View {
        VideoPlayer(player: previewPlayer)
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .clipShape(.rect(cornerRadius: 12))
            .task(id: url) { previewPlayer = AVPlayer(url: url) }
            .onDisappear { previewPlayer?.pause() }
            .accessibilityLabel("Local preview of the result")
    }
}

private extension URL {
    var fileSize: Int64 { Int64((try? resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
}
