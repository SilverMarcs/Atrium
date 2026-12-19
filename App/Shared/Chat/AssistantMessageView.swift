import SwiftUI

extension TranscriptMessage {
    var replyText: String? {
        guard t3?.folded != true else { return nil }
        let texts = blocks.compactMap(\.text)
        return texts.isEmpty ? nil : texts.joined(separator: "\n\n")
    }
}

struct AssistantMessageView: View {
    let message: TranscriptMessage
    var fork: (() -> Void)?
    #if os(macOS)
    /// Written here, read only by the actions, so hovering doesn't redraw the reply.
    @State private var hover = ReplyHover()
    #endif

    /// Match T3's whole-second live clock. Completed labels come from its feed.
    private func workingDuration(since start: Date, at now: Date) -> String {
        let elapsed = max(0, Int(now.timeIntervalSince(start)))
        let hours = elapsed / 3600
        let minutes = elapsed / 60 % 60
        let seconds = elapsed % 60
        if hours == 0 { return minutes == 0 ? "\(seconds)s" : "\(minutes)m \(seconds)s" }
        if minutes == 0 { return seconds == 0 ? "\(hours)h" : "\(hours)h \(seconds)s" }
        return "\(hours)h \(minutes)m \(seconds)s"
    }

    var body: some View {
        let foldID = message.t3?.folded == true ? message.id : nil
        let text = message.replyText
        let showReplyActions = message.t3?.showReplyActions == true
        VStack(alignment: .leading, spacing: 10) {
            if let render = message.t3?.html {
                HTMLRenderView(render: render)
            } else if let start = message.t3?.workingSince {
                TimelineView(.periodic(from: start, by: 1)) { tick in
                    Text("Working for \(workingDuration(since: start, at: tick.date))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.background.secondary, in: .capsule)
                }
            } else if let foldID {
                AssistantStepsButton(summary: message.t3?.label, foldID: foldID)
            } else {
                ForEach(message.blocks.filter { $0.text == nil }) { step in
                    AssistantStepRow(step: step)
                        .font(.body)
                        .lineLimit(1)
                }
            }
            if let text {
                MarkdownText(text: text)
            }
            if showReplyActions, text != nil || fork != nil {
                #if os(macOS)
                ReplyActions(text: text, fork: fork, hover: hover)
                #else
                ReplyActions(text: text, fork: fork)
                #endif
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        #if os(macOS)
        .contentShape(.rect)
        .onHover { [hover] in hover.isHovered = $0 }
        #endif
        #if os(iOS)
        .animation(.default, value: showReplyActions)
        #endif
    }
}
