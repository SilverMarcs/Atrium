import SwiftUI

extension EnvironmentValues {
    @Entry var runningStepIDs: Set<String> = []
}

/// One entry in the steps sheet.
struct AssistantStepRow: View {
    let step: TranscriptBlock
    @Environment(\.runningStepIDs) private var runningStepIDs
    @ScaledMetric(relativeTo: .body) private var iconSize = 15

    var body: some View {
        HStack(spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: step.symbolName)
                    .resizable()
                    .scaledToFit()
                    .frame(width: iconSize, height: iconSize)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text.toolLabel(step)
            }
            if runningStepIDs.contains(step.id) {
                Spacer(minLength: 0)
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Running in background")
            }
        }
    }
}

extension Text {
    static func toolLabel(_ step: TranscriptBlock) -> Text {
        toolLabel(step.title, isCommand: step.toolCount == 1 && step.latestToolCall?.kind == .command)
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
