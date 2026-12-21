import SwiftUI

struct AssistantStepsButton: View {
    let steps: [TranscriptBlock]
    var isActivity = false
    @State private var showingSteps = false

    var body: some View {
        Button {
            showingSteps = true
        } label: {
            HStack(spacing: 7) {
                if isActivity {
                    ActivityCountsLabel(steps: steps)
                } else {
                    Image(systemName: "list.bullet")
                    Text(steps.count == 1 ? "1 step" : "\(steps.count) steps")
                        .font(.caption.monospacedDigit())
                }
                Image(systemName: "chevron.right")
                    .imageScale(.small)
                    .foregroundStyle(.secondary)
            }
            .font(isActivity ? .subheadline.monospacedDigit() : .body)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(.background.secondary, in: .rect(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showingSteps) {
            AssistantStepsSheet(steps: steps, isActivity: isActivity)
        }
    }
}

struct ActivityCountsLabel: View {
    let steps: [TranscriptBlock]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let counts = steps.activityCounts
        // Keep each icon with its count when a long run wraps.
        let parts = counts.map { Text("\(Image(systemName: $0.symbol))\u{a0}\($0.count)") }
        if let first = parts.first {
            parts.dropFirst().reduce(first) { Text("\($0)\u{2002}\($1)") }
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.numericText())
                .animation(reduceMotion ? nil : .snappy, value: steps.count)
                .accessibilityLabel(counts.map { "\($0.label), \($0.count)" }.joined(separator: ", "))
        }
    }
}
