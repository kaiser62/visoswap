import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section("Backend") {
                TextField("Server URL", text: $model.serverURLString).textFieldStyle(.roundedBorder)
                SecureField("Access key (optional)", text: $model.apiKey).textFieldStyle(.roundedBorder)
                HStack {
                    Button("Connect") { Task { await model.applyServerURL() } }.buttonStyle(.borderedProminent)
                    Text(model.connected == true ? "Connected" : model.connected == false ? "Not reachable" : "").foregroundStyle(.secondary)
                }
                Text("Run the backend with  python -m backend.main  (default port 8000).").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped).padding()
    }
}
