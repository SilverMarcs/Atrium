import SwiftUI

/// Related prompts sit closer together than messages from different speakers.
enum ChatMessageSpacing {
    static let standard: CGFloat = 16

    static func before(_ message: TranscriptMessage, after previous: MessageRole?) -> CGFloat {
        if let grouped = message.t3?.grouped, previous != nil {
            return grouped ? 6 : standard
        }
        return before(message.role, after: previous)
    }

    static func before(_ role: MessageRole, after previous: MessageRole?) -> CGFloat {
        guard let previous else { return 0 }
        return previous == .user && role == .user ? 6 : standard
    }
}
