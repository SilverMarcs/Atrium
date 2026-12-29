import SwiftUI

struct ReplyProgressHeader: View {
    let timing: ReplyOutline.Timing?
    let noteCount: Int
    let showSteps: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .leading) { content }
    }

    @ViewBuilder private var content: some View {
        if noteCount > 0 {
            Button(action: showSteps) {
                HStack(spacing: 4) {
                    label
                    Image(systemName: "chevron.right").imageScale(.small)
                }
                .contentShape(.rect.inset(by: -6))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityHint("Show steps")
            .transition(.replyStatus(reduceMotion: reduceMotion))
        } else if timing != nil {
            ZStack(alignment: .leading) { label }
                .foregroundStyle(.secondary)
                .transition(.replyStatus(reduceMotion: reduceMotion))
        }
    }

    @ViewBuilder private var label: some View {
        switch timing {
        case .working(let start):
            WorkingTime(start: start)
                .transition(.replyStatus(reduceMotion: reduceMotion))
        case .worked(let seconds):
            Text("Worked for \(Duration.seconds(seconds).formatted(.elapsed))")
                .fontWeight(.medium)
                .monospacedDigit()
                .transition(.replyStatus(reduceMotion: reduceMotion))
        case nil:
            Text(noteCount == 1 ? "1 step" : "\(noteCount) steps")
        }
    }
}

private struct WorkingTime: View {
    let start: Date?

    var body: some View {
        if let start, start <= .now {
            // Counts up by itself.
            Text("Working for \(TimeDataSource<Duration>.durationOffset(to: start), format: .elapsed)")
                .fontWeight(.medium)
                .monospacedDigit()
        } else {
            Text("Working")
        }
    }
}

extension FormatStyle where Self == Duration.UnitsFormatStyle {
    /// Such as `32s` and `1m 5s`.
    static var elapsed: Self {
        .units(allowed: [.hours, .minutes, .seconds], width: .narrow, fractionalPart: .hide(rounded: .down))
    }
}
