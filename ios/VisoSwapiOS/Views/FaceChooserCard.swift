import SwiftUI

/// "Active Source Face" card of the New Project screen: pick from the library or add a new face.
struct FaceChooserCard: View {
    @Bindable var model: NewProjectModel
    @Environment(SessionModel.self) private var session

    var body: some View {
        Card("Active Source Face") {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(session.faces) { face in
                        Button { model.selectedFaceID = face.faceId } label: {
                            FaceThumb(face: face, size: 52, selected: face.faceId == model.selectedFaceID)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(face.displayName ?? "Face")
                        .accessibilityAddTraits(face.faceId == model.selectedFaceID ? .isSelected : [])
                    }
                    AddFaceButton(size: 52) { face in model.selectedFaceID = face.faceId }
                }
                .padding(2)
            }
            .scrollIndicators(.hidden)
            Text("New faces: pick a photo, then crop to the face. The video's main face is picked for you.")
                .font(.caption).foregroundStyle(.vsMuted)
        }
        .onAppear { if model.selectedFaceID == nil { model.selectedFaceID = session.faces.first?.faceId } }
        .onChange(of: session.faces) { _, faces in
            if model.selectedFaceID == nil || !faces.contains(where: { $0.faceId == model.selectedFaceID }) {
                model.selectedFaceID = faces.first?.faceId
            }
        }
    }
}
