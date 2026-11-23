import SwiftUI
import AppKit
import UniformTypeIdentifiers
import VisoSwapCore

struct FacesView: View {
    @EnvironmentObject var model: AppModel
    var onSelected: () -> Void = {}
    @State private var toDelete: Face?

    private let columns = [GridItem(.adaptive(minimum: 120, maximum: 160), spacing: 12)]

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text("Face library").font(.headline)
                Spacer()
                Button { pick() } label: { Label("Add face…", systemImage: "plus") }
                Button { Task { await model.refreshFaces() } } label: { Image(systemName: "arrow.clockwise") }
            }.padding([.horizontal, .top], 12)
            if model.faces.isEmpty {
                ContentUnavailable(title: "No faces yet", detail: "Add a photo of the face to swap in.")
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(model.faces) { f in
                            let active = f.faceId == model.project?.sourceFaceId
                            Button {
                                Task { await model.activate(f); onSelected() }
                            } label: {
                                VStack {
                                    AsyncImage(url: model.client.absolute(f.thumbnailUrl ?? f.url)) { img in
                                        img.resizable().scaledToFill()
                                    } placeholder: { Color.gray.opacity(0.2) }
                                    .frame(width: 120, height: 120).clipShape(RoundedRectangle(cornerRadius: 10))
                                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(active ? Color.accentColor : .clear, lineWidth: 3))
                                    Text(f.displayName ?? String(f.faceId.prefix(8))).font(.caption).lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Delete", role: .destructive) { Task { await model.deleteFace(f, force: false) } }
                                Button("Force delete (stops runs using it)", role: .destructive) { toDelete = f }
                            }
                        }
                    }.padding(12)
                }
            }
        }
        .task { await model.refreshFaces() }
        .alert("Force delete face?", isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } })) {
            Button("Force delete", role: .destructive) { if let f = toDelete { Task { await model.deleteFace(f, force: true) } } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Any project using this face is released and its run stopped.") }
    }

    private func pick() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]
        p.allowsMultipleSelection = true
        if p.runModal() == .OK { for u in p.urls { Task { await model.uploadFace(u) } } }
    }
}
