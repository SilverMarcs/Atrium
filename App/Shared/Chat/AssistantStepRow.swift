import SwiftUI

/// One step in the timeline or steps sheet.
struct AssistantStepRow: View {
    let step: TranscriptBlock
    @ScaledMetric(relativeTo: .body) private var iconSize = 15

    var body: some View {
        if let text = step.text {
            MarkdownText(text: text)
        } else {
            HStack(spacing: 8) {
                Image(systemName: step.symbolName)
                    .resizable()
                    .scaledToFit()
                    .frame(width: iconSize, height: iconSize)
                    .accessibilityHidden(true)
                Text(step.title)
            }
            .foregroundStyle(.secondary)
        }
    }
}
