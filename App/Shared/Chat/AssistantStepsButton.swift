import SwiftUI

/// Only completed T3 folds open a steps sheet. Live activity stays inline.
struct AssistantStepsButton: View {
    let summary: String?
    let foldID: String
    @State private var showingSteps = false

    var body: some View {
        Button {
            showingSteps = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "list.bullet")
                    .imageScale(.small)
                Text(summary ?? "Steps")
                    .font(.caption.monospacedDigit())
                Image(systemName: "chevron.right")
                    .imageScale(.small)
                    .foregroundStyle(.secondary)
            }
            .font(.body)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.background.secondary, in: .capsule)
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showingSteps) {
            AssistantStepsSheet(foldID: foldID)
        }
    }
}
