import SwiftUI

/// Placeholder: face library with pick, crop, upload and activate.
struct FacesView: View {
    var body: some View {
        ScreenScaffold(title: "Faces", subtitle: "Source face library") {
            Card("Library") {
                Text("Faces uploaded to this backend appear here.")
                    .font(.footnote).foregroundStyle(.vsMuted)
            }
        }
    }
}

#Preview { FacesView() }
