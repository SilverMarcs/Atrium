import Foundation

extension TranscriptBlock {
    var symbolName: String {
        if text != nil { return "text.bubble" }
        if let reporter { return reporter.event == nil ? "arrowshape.turn.up.backward" : "bell" }
        switch event {
        case .stopped: return "stop.circle"
        case .compacted: return "arrow.down.right.and.arrow.up.left"
        case nil: return "wrench.and.screwdriver"
        }
    }

    /// What it reads as, as a step or a pill.
    var title: String {
        switch event {
        case .stopped: "Stopped"
        case .compacted: "Context compacted"
        case nil: reporter?.title ?? Self.toolCalls(toolCount)
        }
    }

    static func toolCalls(_ count: Int) -> String {
        count == 1 ? "1 tool call" : "\(count) tool calls"
    }
}
