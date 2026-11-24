import SwiftUI
import UIKit

/// Why Save to Photos was refused, with a way to the Settings page where the user can allow it.
struct PhotosAccessNotice: View {
    let access: PhotosAccess
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let message = access.message {
            VStack(alignment: .leading, spacing: 6) {
                Label(message, systemImage: "photo.badge.exclamationmark")
                    .font(.footnote)
                    .foregroundStyle(.vsWarn)
                if access.canOpenSettings, let url = URL(string: UIApplication.openSettingsURLString) {
                    Button("Open Settings", systemImage: "gear") { openURL(url) }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                }
            }
            .accessibilityElement(children: .contain)
        }
    }
}
