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

    var body: some View {
        let foldID = message.t3?.folded == true ? message.id : nil
        let steps = message.blocks.filter { $0.text == nil }
        let text = message.replyText
        let isStreaming = message.t3?.streaming == true
        VStack(alignment: .leading, spacing: 10) {
            if foldID != nil || !steps.isEmpty {
                AssistantStepsButton(steps: steps, summary: message.t3?.label, foldID: foldID)
            }
            if let text {
                MarkdownText(text: text)
            }
            if !isStreaming, text != nil || fork != nil {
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
        .animation(.default, value: isStreaming)
        #endif
    }
}
