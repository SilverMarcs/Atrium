import SwiftUI

/// One step in the steps sheet.
struct AssistantStepRow: View {
    let step: TranscriptBlock

    var body: some View {
        if let text = step.text {
            MarkdownText(text: text)
        } else {
            Label(step.stepTitle, systemImage: step.symbolName)
                .foregroundStyle(.secondary)
        }
    }
}
