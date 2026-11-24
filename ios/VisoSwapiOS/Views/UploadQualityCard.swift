import SwiftUI

/// Upload quality options with size estimates, the tunnel-cap rule and the trim fallback.
struct UploadQualityCard: View {
    @Bindable var model: NewProjectModel

    var body: some View {
        Card("Upload quality") {
            ForEach(UploadQuality.allCases) { q in option(q) }
            if model.video?.isHDR == true && model.quality != .original {
                Text("HDR video is converted to SDR (BT.709).").font(.caption).foregroundStyle(.vsMuted)
            }
            if model.cap != nil { trimSection }
            Text("Sizes are estimates at fixed bitrates; the real size is checked after compressing.")
                .font(.caption2).foregroundStyle(.vsMuted).italic()
            if let actual = model.overCapActual {
                Text("The compressed file came out at \(actual.formatted(.byteCount(style: .file))), still over the limit. Trim the clip or use 480p.")
                    .font(.caption).foregroundStyle(.vsBad)
            }
        }
    }

    private func option(_ q: UploadQuality) -> some View {
        let size = model.estimate(for: q)
        let fits = model.fits(q)
        let selected = model.quality == q
        return Button {
            model.quality = q
        } label: {
            HStack {
                Text(q.title).fontWeight(selected ? .bold : .regular)
                Text("· ≈ \(size.formatted(.byteCount(style: .file)))").foregroundStyle(.vsMuted)
                Spacer()
                if !fits {
                    Text(q == .original ? "LAN only (over \(UploadEstimate.tunnelCapBytes.formatted(.byteCount(style: .file))) tunnel cap)" : "over the limit")
                        .font(.caption).foregroundStyle(.vsWarn)
                } else if selected {
                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor).accessibilityHidden(true)
                }
            }
            .font(.footnote)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(selected ? Color.vsActive : .clear, in: .rect(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).stroke(selected ? Color.accentColor : .vsLine) }
            .opacity(fits || selected ? 1 : 0.55)
        }
        .buttonStyle(.plain)
        .disabled(!fits && q == .original)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private var trimSection: some View {
        if let video = model.video, !model.fits(model.quality == .original ? .p480 : model.quality) || model.isTrimmed {
            VStack(alignment: .leading, spacing: 6) {
                Text(model.needsTrim ? "Too long for the tunnel even at 480p" : "Trim to fit")
                    .font(.footnote.weight(.semibold)).foregroundStyle(.vsWarn)
                Button("Trim to fit the limit", systemImage: "scissors") { model.trimToFit() }
                    .buttonStyle(.bordered).controlSize(.small)
                LabeledContent("Start") {
                    Slider(value: $model.trimStart, in: 0...max(video.duration - 1, 1))
                }
                .font(.caption)
                Text("Keeping \(Duration.seconds(model.keptDuration).formatted(.time(pattern: .minuteSecond))) of \(Duration.seconds(video.duration).formatted(.time(pattern: .minuteSecond)))")
                    .font(.caption).foregroundStyle(.vsMuted)
            }
        }
    }
}
