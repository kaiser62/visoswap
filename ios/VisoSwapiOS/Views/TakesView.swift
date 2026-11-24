import SwiftUI

/// Placeholder: active recording, download, Save to Photos, Share, takes list.
struct TakesView: View {
    var body: some View {
        ScreenScaffold(title: "Takes", subtitle: "Results and exports") {
            Card("Active Recording") {
                Text("Recording status, download and Save to Photos.")
                    .font(.footnote).foregroundStyle(.vsMuted)
            }
            Card("Takes") {
                Text("Takes are lost when the Kaggle or Colab kernel stops. Download them first.")
                    .font(.footnote).foregroundStyle(.vsMuted)
            }
        }
    }
}

#Preview { TakesView() }
