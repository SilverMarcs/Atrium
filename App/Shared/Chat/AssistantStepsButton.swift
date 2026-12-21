import SwiftUI

struct AssistantStepsButton: View {
    let steps: [TranscriptBlock]
    @State private var showingSteps = false

    var body: some View {
        Button {
            showingSteps = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "list.bullet")
                Text(steps.count == 1 ? "1 step" : "\(steps.count) steps")
                    .font(.caption.monospacedDigit())
                Image(systemName: "chevron.right")
                    .foregroundStyle(.secondary)
            }
            .imageScale(.small)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.background.secondary, in: .capsule)
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showingSteps) {
            AssistantStepsSheet(steps: steps)
        }
    }
}
