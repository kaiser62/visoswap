import SwiftUI

/// Bottom bar of mockup A: Studio, Faces, Controls, Takes, Queue (the same tabs as the web /mobile page).
struct RootTabView: View {
    @State private var selection: AppTab = .studio

    var body: some View {
        TabView(selection: $selection) {
            Tab("Studio", systemImage: "play.rectangle", value: AppTab.studio) { StudioView() }
            Tab("Faces", systemImage: "face.smiling", value: AppTab.faces) { FacesView() }
            Tab("Controls", systemImage: "slider.horizontal.3", value: AppTab.controls) { ControlsView() }
            Tab("Takes", systemImage: "film.stack", value: AppTab.takes) { TakesView() }
            Tab("Queue", systemImage: "chart.bar.doc.horizontal", value: AppTab.queue) { QueueView() }
        }
    }
}

#Preview {
    RootTabView()
}
