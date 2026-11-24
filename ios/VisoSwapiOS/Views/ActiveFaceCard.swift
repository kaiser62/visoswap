import SwiftUI
import VisoSwapCore

/// Shows the source face of the open project (the target face in the video is chosen automatically).
struct ActiveFaceCard: View {
    let studio: StudioModel
    @Environment(SessionModel.self) private var session

    private var face: Face? {
        guard let id = studio.project?.sourceFaceId else { return nil }
        return session.faces.first { $0.faceId == id }
    }

    var body: some View {
        Card("Active Face") {
            HStack(spacing: 12) {
                if let face {
                    FaceThumb(face: face, size: 52, selected: true)
                    VStack(alignment: .leading) {
                        Text(face.displayName ?? "Face").font(.footnote.weight(.semibold))
                        Text("Target face is chosen automatically.").font(.caption).foregroundStyle(.vsMuted)
                    }
                } else {
                    Text("No face selected. Pick one in the Faces tab.").font(.footnote).foregroundStyle(.vsMuted)
                }
            }
        }
    }
}
