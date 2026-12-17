import SwiftUI

/// Related prompts sit closer together than messages from different speakers.
enum ChatMessageSpacing {
    static let standard: CGFloat = 16
    static let command: CGFloat = 10

    static func before(_ message: TranscriptMessage, after previous: TranscriptMessage?) -> CGFloat {
        guard let previous else { return 0 }
        if message.role == .assistant, message.isCommandRow || previous.isCommandRow {
            return command
        }
        if let grouped = message.t3?.grouped {
            return grouped ? 6 : standard
        }
        return before(message.role, after: previous.role)
    }

    static func before(_ role: MessageRole, after previous: MessageRole?) -> CGFloat {
        guard let previous else { return 0 }
        return previous == .user && role == .user ? 6 : standard
    }
}

private extension TranscriptMessage {
    var isCommandRow: Bool {
        blocks.first?.latestToolCall?.isCommand == true
    }
}
