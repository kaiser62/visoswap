import SwiftUI

/// Placeholder: target video source, upload quality, source face, run mode, then the player.
struct StudioView: View {
    var body: some View {
        ScreenScaffold(title: "New project", subtitle: "Tap to switch project") {
            Card("Target Video Source") {
                Text("Pick a video from Photos or Files, or paste a URL.")
                    .font(.footnote).foregroundStyle(.vsMuted)
            }
            Card("Active Source Face") {
                Text("The video's main face is picked for you.")
                    .font(.footnote).foregroundStyle(.vsMuted)
            }
            Card("Run Mode") {
                Text("Stream-Live, Interval or Export.")
                    .font(.footnote).foregroundStyle(.vsMuted)
            }
        }
    }
}

#Preview { StudioView() }
