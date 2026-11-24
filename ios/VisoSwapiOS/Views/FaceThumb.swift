import SwiftUI
import VisoSwapCore

/// Rounded face thumbnail with the selection ring of mockup A.
struct FaceThumb: View {
    let face: Face
    var size: Double = 52
    var selected = false

    var body: some View {
        RemoteImage(path: face.thumbnailUrl ?? face.url)
            .frame(width: size, height: size)
            .clipShape(.rect(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).stroke(selected ? Color.accentColor : .clear, lineWidth: 2) }
    }
}
