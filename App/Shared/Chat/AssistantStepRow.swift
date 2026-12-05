import SwiftUI

/// One step in the steps sheet.
struct AssistantStepRow: View {
    let step: TranscriptBlock

    var body: some View {
        Label(step.stepTitle, systemImage: step.symbolName)
            .foregroundStyle(.secondary)
    }
}
