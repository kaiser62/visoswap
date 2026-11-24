import SwiftUI

/// Placeholder: Backends list and per-backend Settings (URL, access key, quality, playback).
struct ControlsView: View {
    var body: some View {
        ScreenScaffold(title: "Controls", subtitle: "Backend, Quality, Playback") {
            Card("Saved backends") {
                Text("Kaggle, Colab, Mac and Windows presets go here.")
                    .font(.footnote).foregroundStyle(.vsMuted)
            }
            Card("Quality") {
                Text("Default upload quality and processing scale.")
                    .font(.footnote).foregroundStyle(.vsMuted)
            }
        }
    }
}

#Preview { ControlsView() }
