import Foundation

extension TranscriptBlock {
    var symbolName: String {
        if let reporter { reporter.event == nil ? "arrowshape.turn.up.backward" : "bell" } else { "wrench.and.screwdriver" }
    }

    /// What a step reads as.
    var stepTitle: String {
        reporter?.title ?? Self.toolCalls(toolCount)
    }

    static func toolCalls(_ count: Int) -> String {
        count == 1 ? "1 tool call" : "\(count) tool calls"
    }
}
