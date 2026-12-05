import Foundation

extension TranscriptBlock {
    var symbolName: String {
        if text != nil { return "text.bubble" }
        if let reporter { return reporter.event == nil ? "arrowshape.turn.up.backward" : "bell" }
        return "wrench.and.screwdriver"
    }

    /// What a step reads as.
    var stepTitle: String {
        reporter?.title ?? Self.toolCalls(toolCount)
    }

    static func toolCalls(_ count: Int) -> String {
        count == 1 ? "1 tool call" : "\(count) tool calls"
    }
}
