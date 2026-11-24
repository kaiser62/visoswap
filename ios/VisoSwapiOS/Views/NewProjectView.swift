import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// New Project screen (screen 2 of the plan): video, upload quality, source face, run mode, Upload & Start.
struct NewProjectView: View {
    @Environment(SessionModel.self) private var session
    @Environment(TransferModel.self) private var transfers
    @State private var model: NewProjectModel?

    var body: some View {
        // A stack, not a Group: `.task` does not run on a Group that is empty on the first pass.
        VStack(spacing: 12) {
            if let model { NewProjectForm(model: model) }
        }
        .task { if model == nil { model = NewProjectModel(session: session, transfers: transfers) } }
    }
}

private struct NewProjectForm: View {
    @Bindable var model: NewProjectModel
    @Environment(SessionModel.self) private var session
    @Environment(AppRouter.self) private var router

    @State private var pickerItem: PhotosPickerItem?
    @State private var importingFile = false
    @State private var loadingPick = false
    @State private var pickError: String?

    var body: some View {
        VideoSourceCard(model: model, pickerItem: $pickerItem, importingFile: $importingFile,
                        loading: loadingPick, error: pickError)
        if model.video != nil { UploadQualityCard(model: model) }
        FaceChooserCard(model: model)
        Card("Run Mode") {
            Picker("Run mode", selection: $model.mode) {
                ForEach(RunMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            Text(model.mode.blurb).font(.footnote).foregroundStyle(.vsMuted)
        }
        startSection
            .onChange(of: pickerItem) { _, item in if let item { Task { await loadPhotos(item) } } }
            .fileImporter(isPresented: $importingFile, allowedContentTypes: [.movie, .mpeg4Movie, .quickTimeMovie]) { result in
                Task { await loadFile(result) }
            }
    }

    private var startSection: some View {
        VStack(spacing: 8) {
            if case .failed(let message) = model.phase {
                Label(message, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.vsBad)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if model.phase.isBusy { Text(phaseText).font(.footnote).foregroundStyle(.vsMuted) }
            Button { Task { await start() } } label: {
                Text(buttonTitle).font(.callout.weight(.bold)).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!model.canStart)
            if let blocker = model.blocker, !model.phase.isBusy {
                Text(blocker).font(.caption).foregroundStyle(.vsMuted)
            }
        }
    }

    private var buttonTitle: String {
        if case .failed = model.phase { return "Retry" }
        return model.video == nil && !model.usesURL ? "Upload & Start" : (model.mode == .export ? "Upload & Export" : "Upload & Start")
    }

    private var phaseText: String {
        switch model.phase {
        case .creating: "Creating the project..."
        case .compressing: "Compressing on this phone..."
        case .uploading: "Uploading..."
        case .fetchingURL: "The backend is downloading the video..."
        case .activatingFace: "Setting the source face..."
        case .starting: "Starting the run..."
        default: ""
        }
    }

    private func start() async {
        if await model.start() != nil {
            router.creatingNew = false
            router.tab = .studio
            model.reset()
        }
    }

    private func loadPhotos(_ item: PhotosPickerItem) async {
        loadingPick = true; pickError = nil
        defer { loadingPick = false; pickerItem = nil }
        do {
            guard let movie = try await item.loadTransferable(type: PickedMovie.self) else { pickError = "That video could not be loaded."; return }
            model.setVideo(try await VideoInfo.inspect(movie.url, displayName: "Video \(Date.now.formatted(.dateTime.month().day().hour().minute())).\(movie.url.pathExtension)"))
        } catch { pickError = error.localizedDescription }
    }

    private func loadFile(_ result: Result<URL, Error>) async {
        loadingPick = true; pickError = nil
        defer { loadingPick = false }
        do {
            let source = try result.get()
            let copy = try PickedMovie.copyFromFiles(source)
            model.setVideo(try await VideoInfo.inspect(copy, displayName: source.lastPathComponent))
        } catch { pickError = error.localizedDescription }
    }
}
