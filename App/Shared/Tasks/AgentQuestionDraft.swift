import Foundation

nonisolated struct AgentQuestionDraft: Identifiable {
    let question: AgentQuestion
    var selections: [String] = []
    var text: String

    init(question: AgentQuestion) {
        self.question = question
        text = question.allowCustomAnswer == false ? "" : question.initialAnswer ?? ""
    }

    var id: String { question.id }

    /// T3 validates requirements and converts the draft to a provider response.
    var answers: AgentDecision.Draft {
        .init(selectedOptionValues: selections, customAnswer: selections.isEmpty ? text : nil)
    }
}
