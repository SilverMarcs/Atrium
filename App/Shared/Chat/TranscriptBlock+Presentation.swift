import Foundation

extension TranscriptBlock {
    var symbolName: String {
        if text != nil { return "text.bubble" }
        return "wrench.and.screwdriver"
    }

    /// What a step reads as.
    var stepTitle: String {
        latestToolCall?.summary ?? Self.toolCalls(toolCount)
    }

    static func toolCalls(_ count: Int) -> String {
        count == 1 ? "1 tool call" : "\(count) tool calls"
    }
}
