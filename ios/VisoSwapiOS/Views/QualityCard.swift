import SwiftUI

/// Per-backend defaults: upload quality (tunnels cap uploads at about 100 MB) and the processing scale.
struct QualityCard: View {
    @Environment(BackendStore.self) private var store
    let profile: BackendProfile

    var body: some View {
        Card("Quality") {
            Text("Default upload quality").font(.caption).foregroundStyle(.vsMuted)
            Picker("Default upload quality", selection: qualityBinding) {
                ForEach(UploadQuality.allCases) { q in
                    Text(q == .original && !profile.isLAN ? "Original (LAN)" : q.title).tag(q)
                }
            }
            .pickerStyle(.segmented)
            Text("Resolution: processing scale").font(.caption).foregroundStyle(.vsMuted).padding(.top, 4)
            Picker("Processing scale", selection: scaleBinding) {
                Text("50% Speed").tag(0.5)
                Text("75%").tag(0.75)
                Text("100% Full").tag(1.0)
            }
            .pickerStyle(.segmented)
        }
    }

    private var qualityBinding: Binding<UploadQuality> {
        Binding(get: { profile.defaultQuality }, set: { var p = profile; p.defaultQuality = $0; store.update(p) })
    }

    private var scaleBinding: Binding<Double> {
        Binding(get: { profile.processingScale }, set: { var p = profile; p.processingScale = $0; store.update(p) })
    }
}
