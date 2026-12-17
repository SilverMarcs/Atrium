import SwiftUI

extension AgentInteraction {
    /// What a pending request asks of the user.
    enum Kind {
        case approval, question, terminal
    }

    var kind: Kind {
        if !supportsResponse { return .terminal }
        return questions.isEmpty ? .approval : .question
    }
}

extension AgentInteraction.Kind {
    var symbolName: String {
        switch self {
        case .approval: "hand.raised.fill"
        case .question: "questionmark.bubble.fill"
        case .terminal: "apple.terminal.fill"
        }
    }

    var color: Color {
        switch self {
        case .approval, .terminal: .orange
        case .question: .indigo
        }
    }

    var waitingLabel: String {
        switch self {
        case .approval: "Needs approval"
        case .question: "Has a question"
        case .terminal: "Continue in T3 Code"
        }
    }
}
