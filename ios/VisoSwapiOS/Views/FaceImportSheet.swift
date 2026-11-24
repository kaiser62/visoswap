import SwiftUI
import VisoSwapCore
import UIKit

/// Shows the Vision face crop of a photo and uploads it to the backend's face library.
struct FaceImportSheet: View {
    let imageData: Data
    let onAdded: (Face) -> Void

    @Environment(SessionModel.self) private var session
    @Environment(\.dismiss) private var dismiss

    @State private var result: FaceCropper.Result?
    @State private var preview: UIImage?
    @State private var working = true
    @State private var uploading = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                if let preview {
                    Image(uiImage: preview).resizable().scaledToFit()
                        .clipShape(.rect(cornerRadius: 16))
                        .frame(maxHeight: 360)
                        .accessibilityLabel(result?.faceFound == true ? "Cropped face" : "Whole photo")
                } else if working {
                    ProgressView("Finding the face...")
                }
                if let result, !result.faceFound {
                    Label(result.detectionUnavailable
                          ? "Face detection is unavailable here. The whole photo will be used."
                          : "No face found. The whole photo will be used; a closer photo works better.",
                          systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.vsWarn)
                }
                if let errorText { Text(errorText).font(.footnote).foregroundStyle(.vsBad) }
                Spacer()
                Button { Task { await upload() } } label: {
                    HStack { Text("Add face").fontWeight(.bold); if uploading { ProgressView() } }.frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(result == nil || uploading)
            }
            .padding()
            .navigationTitle("Crop to face")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task { await crop() }
        }
        .presentationDetents([.large])
    }

    private func crop() async {
        do {
            let r = try await FaceCropper.crop(imageData: imageData, wholePhotoIfNoFace: true)
            result = r
            preview = UIImage(data: r.jpeg)
        } catch { errorText = error.localizedDescription }
        working = false
    }

    private func upload() async {
        guard let result else { return }
        uploading = true; errorText = nil
        defer { uploading = false }
        do {
            let url = try FaceCropper.writeTemp(result.jpeg, baseName: "face")
            defer { try? FileManager.default.removeItem(at: url) }
            if let face = await session.uploadFace(fileURL: url) {
                onAdded(face)
                dismiss()
            } else {
                errorText = session.banner?.message ?? "The upload failed."
            }
        } catch { errorText = error.localizedDescription }
    }
}
