import SwiftUI

/// Scrubber of mockup A: grey track, accent runs where frames are generated, the playhead, and a
/// marker where the contiguous generated buffer ends.
struct TimelineScrubber: View {
    let current: Double
    let duration: Double
    let generated: [ClosedRange<Double>]
    /// End of the contiguous generated buffer after the playhead, or nil when there is none.
    let bufferEnd: Double?
    let onBegin: () -> Void
    let onChange: (Double) -> Void
    let onEnd: (Double) -> Void

    private let height: Double = 28

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            ZStack(alignment: .leading) {
                Capsule().fill(.vsLine).frame(height: 4)
                ForEach(Array(generated.enumerated()), id: \.offset) { _, run in
                    Capsule().fill(Color.accentColor.opacity(0.55))
                        .frame(width: max(x(run.upperBound, width) - x(run.lowerBound, width), 2), height: 4)
                        .offset(x: x(run.lowerBound, width))
                }
                Capsule().fill(Color.accentColor).frame(width: x(current, width), height: 4)
                if let bufferEnd, duration > 0 {
                    Rectangle().fill(.vsWarn).frame(width: 2, height: height - 6).offset(x: x(bufferEnd, width) - 1)
                }
                Circle().fill(.vsText).frame(width: 16, height: 16).offset(x: x(current, width) - 8)
            }
            .frame(height: height)
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        onBegin()
                        onChange(time(at: value.location.x, width: width))
                    }
                    .onEnded { value in onEnd(time(at: value.location.x, width: width)) }
            )
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel("Playback position")
        .accessibilityValue("\(format(current)) of \(format(duration))")
        .accessibilityAdjustableAction { direction in
            let step = max(duration / 20, 1)
            switch direction {
            case .increment: onEnd(min(current + step, duration))
            case .decrement: onEnd(max(current - step, 0))
            @unknown default: break
            }
        }
    }

    private func x(_ t: Double, _ width: Double) -> Double {
        guard duration > 0 else { return 0 }
        return min(max(t / duration, 0), 1) * width
    }

    private func time(at x: Double, width: Double) -> Double {
        guard duration > 0 else { return 0 }
        return min(max(x / width, 0), 1) * duration
    }

    private func format(_ t: Double) -> String { Duration.seconds(t).formatted(.time(pattern: .minuteSecond)) }
}
