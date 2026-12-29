import SwiftUI

struct ReplyProgressHeader: View {
    let timing: ReplyOutline.Timing?
    let noteCount: Int
    let showSteps: () -> Void

    var body: some View {
        if noteCount > 0 {
            Button(action: showSteps) {
                HStack(spacing: 4) {
                    label
                    Image(systemName: "chevron.right").imageScale(.small)
                }
                .contentShape(.rect.inset(by: -6))
            }
            .buttonStyle(.plain)
            .font(.callout)
            .foregroundStyle(.secondary)
            .accessibilityHint("Show steps")
        } else if timing != nil {
            label.font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var label: some View {
        switch timing {
        case .working(let start):
            WorkingTime(start: start)
        case .worked(let seconds):
            let duration = Duration.seconds(seconds)
            let time = duration.formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
            Text("Worked for \(time)").monospacedDigit()
        case nil:
            Text(noteCount == 1 ? "1 step" : "\(noteCount) steps")
        }
    }
}

struct WorkingTime: View {
    let start: Date?

    var body: some View {
        if let start, start <= .now {
            HStack(spacing: 4) {
                Text("Working for")
                Text(start, style: .timer).monospacedDigit().fixedSize()
            }
            .accessibilityElement(children: .combine)
        } else {
            Text("Working")
        }
    }
}
