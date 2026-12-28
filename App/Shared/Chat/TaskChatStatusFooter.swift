import SwiftUI

/// Standalone while the agent thinks, then embedded in the first tool chip.
struct TaskChatStatusFooter: View {
    let status: AgentThreadStatus
    var toolCall: TranscriptToolCall?
    var entering = false
    var activity: String? { TranscriptToolCall.activity(for: toolCall, status: status, compact: true) }
    #if os(macOS)
    @Environment(\.controlSize) private var controlSize
    #endif

    var body: some View {
        HStack(spacing: 6) {
            ProgressView()
                #if os(macOS)
                .controlSize(controlSize == .mini ? .mini : .small)
                #endif
                .fixedSize()
                .scaleEffect(entering ? 1.4 : 1)
                .accessibilityLabel("In progress")
            if let activity {
                Text(verbatim: activity)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .contentTransition(.numericText())
                    .clipped()
                    .opacity(entering ? 0 : 1)
                    .frame(width: entering ? 0 : nil, alignment: .leading)
            }
        }
    }
}
