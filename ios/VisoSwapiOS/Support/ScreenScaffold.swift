import SwiftUI

/// Header plus scrolling card column shared by the placeholder screens.
struct ScreenScaffold<Content: View>: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    var status: LocalizedStringKey = "Idle"
    var isLive = false
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            HeaderBar(title: title, subtitle: subtitle, status: status, isLive: isLive)
            ScrollView {
                VStack(spacing: 12) { content }
                    .padding(12)
            }
        }
        .background(.vsBackground)
    }
}
