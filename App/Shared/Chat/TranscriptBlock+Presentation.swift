import Foundation

extension TranscriptBlock {
    var symbolName: String {
        if text != nil { return "text.bubble" }
        if latestToolCall?.isCommand == true { return "terminal" }
        return "gearshape"
    }

    /// What a step reads as.
    var stepTitle: String {
        latestToolCall?.summary ?? Self.toolCalls(toolCount)
    }

    static func toolCalls(_ count: Int) -> String {
        count == 1 ? "1 tool call" : "\(count) tool calls"
    }
}
