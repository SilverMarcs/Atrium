import SwiftUI

/// Keep active-turn geometry stable while questions or approvals wait in a sheet.
/// Once the agent calls a tool, the latest call shows beside the spinner.
struct TaskChatStatusFooter: View {
    let status: AgentThreadStatus
    var toolCall: TranscriptToolCall?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    var body: some View {
        switch status {
        case .processing, .waiting:
            HStack(spacing: 8) {
                ProgressView()
                    #if os(macOS)
                    .controlSize(.small)
                    #endif
                if let activity = TranscriptToolCall.activity(for: toolCall, status: status) {
                    Text.toolLabel(clipped(activity), isCommand: status == .processing && toolCall?.kind == .command)
                        .lineLimit(1)
                        .contentTransition(.numericText())
                        .animation(reduceMotion ? nil : .snappy, value: activity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        default:
            EmptyView()
        }
    }

    private func clipped(_ text: String) -> String {
        #if os(iOS)
        if sizeClass == .compact { return text }
        #endif
        return text.count > 75 ? String(text.prefix(74)) + "…" : text
    }
}
