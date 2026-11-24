import AVKit
import SwiftUI
import VisoSwapCore

/// Takes tab (screen 5, Results): the active recording with download, preview, Save to Photos, Share,
/// and the global list of takes with a PARTIAL badge.
struct TakesView: View {
    @Environment(SessionModel.self) private var session
    @Environment(TransferModel.self) private var transfers
    @State private var results: ResultsModel?
    @State private var deleting: Take?

    var body: some View {
        ScreenScaffold {
            if let results {
                if let studio = session.studio { ActiveRecordingCard(studio: studio, results: results) }
                takesCard(results)
                if let message = results.message {
                    Text(message).font(.footnote).foregroundStyle(.vsMuted).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .task { if results == nil { results = ResultsModel(session: session, transfers: transfers) } }
        .task(id: session.epoch) { await session.loadTakes() }
        .refreshable { await session.loadTakes(); await session.studio?.refreshStatus() }
        .confirmationDialog("Delete this take from the backend?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { take in
            Button("Delete \(take.name)", role: .destructive) { Task { await session.deleteTake(take) } }
        }
    }

    private func takesCard(_ results: ResultsModel) -> some View {
        Card("Takes") {
            if session.takes.isEmpty {
                Text("No takes on this backend yet.").font(.footnote).foregroundStyle(.vsMuted)
            }
            ForEach(session.takes) { take in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(take.name).font(.footnote).lineLimit(2)
                            if take.partial { Text("PARTIAL").font(.caption2.weight(.bold)).foregroundStyle(.vsWarn)
                                .padding(.horizontal, 5).padding(.vertical, 2).background(Color.vsWarn.opacity(0.2), in: .rect(cornerRadius: 4)) }
                        }
                        Text(take.bytes.formatted(.byteCount(style: .file))).font(.caption).foregroundStyle(.vsMuted)
                    }
                    Spacer()
                    if results.downloading.contains(ResultsModel.takeKey(take.name)) {
                        ProgressView()
                    } else if let file = results.local(ResultsModel.takeKey(take.name), matching: "\(take.bytes)") {
                        ShareLink(item: file).frame(minWidth: 44, minHeight: 44)
                    } else {
                        Button("Download", systemImage: "arrow.down.circle") { Task { await results.downloadTake(take) } }
                            .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
                    }
                    Button("Delete", systemImage: "trash", role: .destructive) { deleting = take }
                        .labelStyle(.iconOnly).foregroundStyle(.vsBad).frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.borderless)
                .padding(.vertical, 4)
                if take.id != session.takes.last?.id { Divider() }
            }
            Text("Takes are lost when the Kaggle/Colab kernel stops. Download them first.")
                .font(.caption2).foregroundStyle(.vsMuted).italic()
        }
    }
}
