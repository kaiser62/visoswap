import SwiftUI

/// Header, banner and scrolling card column shared by the tab screens.
struct ScreenScaffold<Content: View>: View {
    var title: String?
    var subtitle: String?
    var showsHeader = true
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            if showsHeader { SessionHeader(title: title, subtitle: subtitle) }
            BannerView()
            TransferStrip()
            ScrollView {
                VStack(spacing: 12) { content }
                    .padding(12)
            }
        }
        .background(.vsBackground)
    }
}
