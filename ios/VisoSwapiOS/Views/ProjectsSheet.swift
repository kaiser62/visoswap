import SwiftUI
import VisoSwapCore

/// Project switcher: list, open, rename, delete, and start a new project (P2.2).
struct ProjectsSheet: View {
    @Environment(SessionModel.self) private var session
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss

    @State private var renaming: Project?
    @State private var renameText = ""
    @State private var deleting: Project?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button("New project", systemImage: "plus") {
                        router.creatingNew = true
                        router.tab = .studio
                        dismiss()
                    }
                }
                Section("Projects on \(session.backend?.name ?? "no backend")") {
                    if session.projects.isEmpty {
                        Text(session.isLoading ? "Loading..." : "No projects yet. A restarted Kaggle or Colab kernel starts empty.")
                            .font(.footnote).foregroundStyle(.vsMuted)
                    }
                    ForEach(session.projects) { project in
                        Button { open(project) } label: { ProjectRow(project: project, isSelected: project.id == session.selectedProjectID) }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing) {
                                Button("Delete", systemImage: "trash", role: .destructive) { deleting = project }
                                Button("Rename", systemImage: "pencil") { renameText = project.name; renaming = project }
                                    .tint(.accentColor)
                            }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Projects")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .refreshable { await session.loadProjects() }
            .alert("Rename project", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $renameText)
                Button("Cancel", role: .cancel) { renaming = nil }
                Button("Rename") {
                    if let p = renaming { Task { await session.renameProject(p.id, to: renameText) } }
                    renaming = nil
                }
            }
            .confirmationDialog("Delete this project and its generated frames?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { project in
                Button("Delete \(project.name)", role: .destructive) { Task { await session.deleteProject(project.id) } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func open(_ project: Project) {
        router.creatingNew = false
        session.open(project.id)
        router.tab = .studio
        dismiss()
    }
}
