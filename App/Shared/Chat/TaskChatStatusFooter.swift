import SwiftUI

/// Keep active-turn geometry stable while questions or approvals wait in a sheet.
/// Once the agent calls a tool, the latest call shows beside the spinner.
struct TaskChatStatusFooter: View {
    let status: AgentThreadStatus
    var toolCall: TranscriptToolCall?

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
                    label(activity.title, command: activity.command)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        default:
            EmptyView()
        }
    }

    private func label(_ title: String, command: String?) -> Text {
        let verb = Text(verbatim: clipped(title)).foregroundStyle(.secondary)
        guard let command else { return verb }
        let detail = Text(verbatim: clipped(command, after: title + " ")).foregroundStyle(.tertiary)
        return Text("\(verb) \(detail)")
    }

    private func clipped(_ text: String, after prefix: String = "") -> String {
        #if os(iOS)
        if sizeClass == .compact { return text }
        #endif
        let limit = 75 - prefix.count
        return text.count > limit ? String(text.prefix(limit - 1)) + "…" : text
    }
}
