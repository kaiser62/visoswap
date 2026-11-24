import PhotosUI
import SwiftUI

/// "Target Video Source" card: picked file summary, or Photos / Files / URL pickers.
struct VideoSourceCard: View {
    @Bindable var model: NewProjectModel
    @Binding var pickerItem: PhotosPickerItem?
    @Binding var importingFile: Bool
    let loading: Bool
    let error: String?

    var body: some View {
        Card("Target Video Source") {
            if let video = model.video {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(video.displayName).font(.subheadline.weight(.bold)).lineLimit(1)
                        Text(summary(video)).font(.caption).foregroundStyle(.vsMuted)
                    }
                    Spacer()
                    Button("Remove", role: .destructive) { model.clearVideo() }
                        .buttonStyle(.bordered).controlSize(.small)
                }
            } else {
                HStack(spacing: 8) {
                    PhotosPicker(selection: $pickerItem, matching: .videos) {
                        Label("Photos", systemImage: "photo.on.rectangle").frame(maxWidth: .infinity)
                    }
                    Button { importingFile = true } label: {
                        Label("Files", systemImage: "folder").frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(loading)
                TextField("Or paste a remote video URL", text: $model.urlText)
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if model.usesURL {
                    Text("The backend downloads the URL itself, so nothing is compressed on this phone.")
                        .font(.caption).foregroundStyle(.vsMuted)
                }
            }
            if loading { ProgressView("Reading the video...").font(.footnote) }
            if let error { Text(error).font(.footnote).foregroundStyle(.vsBad) }
        }
    }

    private func summary(_ v: VideoInfo) -> String {
        let length = Duration.seconds(v.duration).formatted(.time(pattern: .minuteSecond))
        return "\(length) · \(v.resolutionLabel) \(v.codec)\(v.isHDR ? " HDR" : "") · \(v.bytes.formatted(.byteCount(style: .file)))"
    }
}
