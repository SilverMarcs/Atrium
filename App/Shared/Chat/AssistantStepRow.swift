import SwiftUI

/// One entry in the steps sheet.
struct AssistantStepRow: View {
    let step: TranscriptBlock
    @ScaledMetric(relativeTo: .body) private var iconSize = 15

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: step.symbolName)
                .resizable()
                .scaledToFit()
                .frame(width: iconSize, height: iconSize)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text.toolLabel(step)
        }
    }
}

extension Text {
    static func toolLabel(_ step: TranscriptBlock, compact: Bool = false) -> Text {
        toolLabel(compact ? step.previewTitle : step.title, isCommand: step.toolCount == 1 && step.latestToolCall?.kind == .command)
    }

    /// Keep one text layout for wrapping in Steps and transitioning in the live row.
    static func toolLabel(_ title: String, isCommand: Bool) -> Text {
        guard isCommand, let range = TranscriptToolCall.executableRange(in: title) else {
            return Text(verbatim: title).foregroundStyle(.secondary)
        }
        let setup = Text(verbatim: String(title[..<range.lowerBound]))
        let name = Text(verbatim: String(title[range])).bold()
        let arguments = Text(verbatim: String(title[range.upperBound...]))
        return Text("\(setup)\(name)\(arguments)").foregroundStyle(.secondary)
    }
}
