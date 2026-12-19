import SwiftUI

/// One step in the timeline or steps sheet.
struct AssistantStepRow: View {
    let step: TranscriptBlock

    var body: some View {
        if let text = step.text {
            MarkdownText(text: text)
        } else if let call = step.latestToolCall {
            HStack(spacing: 6) {
                if step.toolCount > 1 {
                    Text(step.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ToolCallLine(call: call)
            }
        } else {
            Label(step.title, systemImage: step.symbolName)
                .foregroundStyle(.secondary)
        }
    }
}
