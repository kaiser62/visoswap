import SwiftUI
import VisoSwapCore

/// Faces tab: the backend's face library. Tap a face to make it the source face of the open project.
struct FacesView: View {
    @Environment(SessionModel.self) private var session
    @State private var deleting: Face?
    @State private var message: String?

    private let columns = [GridItem(.adaptive(minimum: 84), spacing: 10)]

    var body: some View {
        ScreenScaffold {
            Card("Face library") {
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(session.faces) { face in
                        Button { Task { await activate(face) } } label: {
                            FaceThumb(face: face, size: 84, selected: face.faceId == session.selectedProject?.sourceFaceId)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(face.displayName ?? "Face")
                        .accessibilityHint("Use as the source face of the open project")
                        .accessibilityAddTraits(face.faceId == session.selectedProject?.sourceFaceId ? .isSelected : [])
                        .contextMenu {
                            Button("Delete", systemImage: "trash", role: .destructive) { deleting = face }
                        }
                    }
                    AddFaceButton(size: 84) { _ in }
                }
                if session.faces.isEmpty {
                    Text("No faces yet. Tap + to pick a photo; it is cropped to the face on this phone.")
                        .font(.footnote).foregroundStyle(.vsMuted)
                }
                if let message { Text(message).font(.footnote).foregroundStyle(.vsMuted) }
            }
            Card("About faces") {
                Text("The face in the video is chosen automatically. Tap a face to use it for the open project; changing it clears that project's generated frames.")
                    .font(.footnote).foregroundStyle(.vsMuted)
            }
        }
        .refreshable { await session.loadFaces() }
        .confirmationDialog("Delete this face from the library?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { face in
            Button("Delete face", role: .destructive) { Task { _ = await session.deleteFace(face) } }
            Button("Delete even if a project uses it", role: .destructive) { Task { _ = await session.deleteFace(face, force: true) } }
        }
    }

    private func activate(_ face: Face) async {
        guard let id = session.selectedProjectID else { message = "Create or open a project first."; return }
        if session.studio?.running == true { message = "Stop the run before changing the face."; return }
        message = await session.activate(face, project: id) ? "Face set for this project." : nil
    }
}
