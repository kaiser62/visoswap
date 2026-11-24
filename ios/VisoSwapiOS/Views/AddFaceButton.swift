import PhotosUI
import SwiftUI
import VisoSwapCore

/// "+" tile: pick a photo, crop to the face (Vision), upload to the library, report the new face.
struct AddFaceButton: View {
    var size: Double = 52
    let onAdded: (Face) -> Void

    @State private var item: PhotosPickerItem?
    @State private var photo: PickedPhoto?
    @State private var loadError: String?

    var body: some View {
        PhotosPicker(selection: $item, matching: .images) {
            Image(systemName: "plus")
                .font(.title3)
                .foregroundStyle(.vsMuted)
                .frame(width: size, height: size)
                .background(.vsRaised, in: .rect(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.vsLine, style: StrokeStyle(lineWidth: 1, dash: [4])) }
        }
        .accessibilityLabel("Add face from a photo")
        .onChange(of: item) { _, newItem in
            guard let newItem else { return }
            Task {
                defer { item = nil }
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    photo = PickedPhoto(data: data)
                } else {
                    loadError = "That photo could not be loaded."
                }
            }
        }
        .sheet(item: $photo) { photo in FaceImportSheet(imageData: photo.data, onAdded: onAdded) }
        .alert("Photo", isPresented: Binding(get: { loadError != nil }, set: { if !$0 { loadError = nil } })) {
            Button("OK") { loadError = nil }
        } message: { Text(loadError ?? "") }
    }
}

struct PickedPhoto: Identifiable {
    let id = UUID()
    let data: Data
}
