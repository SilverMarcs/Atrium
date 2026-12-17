import SwiftUI

/// One step in the steps sheet.
struct AssistantStepRow: View {
    let step: TranscriptBlock
    @ScaledMetric(relativeTo: .body) private var iconSize = 14

    var body: some View {
        if let text = step.text {
            MarkdownText(text: text, usesChatFont: false)
        } else {
            Label {
                Text(step.stepTitle)
            } icon: {
                // Symbols differ in size at the same font, so each is fitted to one box.
                Image(systemName: step.symbolName)
                    .resizable()
                    .scaledToFit()
                    .frame(width: iconSize, height: iconSize)
            }
            .foregroundStyle(.secondary)
        }
    }
}
