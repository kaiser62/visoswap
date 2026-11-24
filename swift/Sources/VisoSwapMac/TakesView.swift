import SwiftUI
import AVKit
import VisoSwapCore

struct TakesView: View {
    @EnvironmentObject var model: AppModel
    @State private var playing: Take?

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text("Takes").font(.headline); Spacer()
                Button { Task { await model.refreshTakes() } } label: { Image(systemName: "arrow.clockwise") }
            }.padding([.horizontal, .top], 12)
            if model.takes.isEmpty {
                ContentUnavailable(title: "No takes yet", detail: "Finished runs export here.")
            } else {
                List(model.takes) { t in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(t.name).lineLimit(1)
                            Text("\(ByteCountFormatter.string(fromByteCount: Int64(t.bytes), countStyle: .file)) · \(Date(timeIntervalSince1970: t.modified).formatted(date: .abbreviated, time: .shortened))\(t.partial ? " · partial" : "")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Play") { playing = t }
                        Button(role: .destructive) { Task { await model.deleteTake(t) } } label: { Image(systemName: "trash") }
                    }
                }
            }
        }
        .task { await model.refreshTakes() }
        .sheet(item: $playing) { t in
            VStack {
                VideoPlayer(player: AVPlayer(playerItem: AVPlayerItem(asset: AVURLAsset(url: model.client.takeURL(t), options: model.client.authCookie().map { [AVURLAssetHTTPCookiesKey: [$0]] })))).frame(minWidth: 640, minHeight: 360)
                Button("Close") { playing = nil }.padding(8)
            }
        }
    }
}
