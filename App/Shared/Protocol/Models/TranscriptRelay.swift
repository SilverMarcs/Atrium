import Foundation

/// A user turn another agent wrote: work another session handed this one
/// through Atrium, a subagent's instructions from its agent, or agents
/// reporting back or asking, whether sessions this one handed work to or its
/// agent's own subagents. Agents only take input as user turns, so all arrive
/// as one; apps show none as typed by the user.
nonisolated struct TranscriptRelay: Codable, Sendable, Hashable {
    enum Kind: String, Codable, Sendable {
        /// Work for this session, from another session through Atrium or from
        /// the agent running it as a subagent. Its text blocks hold only the request.
        case task
        /// Agents reporting back or asking, or work the agent left running
        /// telling it what happened, which fold into the reply as steps naming them.
        case results
    }

    /// An agent the message is from.
    struct Sender: Codable, Sendable, Hashable {
        /// Such as `Claude · Fix the failing tests`.
        var name: String
        /// Whether it asks this session a question rather than reporting back.
        var asksQuestion: Bool
        /// The provider session it runs in, when the message says, so the host
        /// can name it as Atrium lists that session.
        var sessionID: String?
        /// What happened, when work the agent left running tells it rather
        /// than an agent reporting back, such as
        /// `Background command "make" completed (exit code 0)`.
        var event: String?

        init(name: String, asksQuestion: Bool = false, sessionID: String? = nil, event: String? = nil) {
            self.name = name
            self.asksQuestion = asksQuestion
            self.sessionID = sessionID
            self.event = event
        }

        /// Where updates on watched pull requests come from.
        static let gitHub = "GitHub"

        /// Whether it's an update on a watched pull request. Other events come
        /// from work the agent left running.
        var isPullRequestUpdate: Bool { event != nil && name == Self.gitHub }

        /// What its step in a reply reads as.
        var title: String {
            event ?? "\(name) reported back"
        }
    }

    var kind: Kind
    /// A task's requester, or each agent reporting back or asking.
    var senders: [Sender]
}

nonisolated extension [TranscriptMessage] {
    /// The conversation as its user follows it: other agents' reports fold
    /// into the reply they arrived during, as steps naming who reported back or
    /// asked, so the only prompts left are the user's own and requests from other agents.
    /// Reports that woke the agent after its turn ended start a reply of their own.
    func foldingReports() -> [TranscriptMessage] {
        var folded: [TranscriptMessage] = []
        for var message in self {
            if message.role == .user, let relay = message.relay, relay.kind == .results {
                message = TranscriptMessage(id: message.id, role: .assistant,
                                            blocks: relay.senders.enumerated().map { .report($1, id: "\(message.id).\($0)") },
                                            isWake: !message.isSteer)
            }
            // Replies the reports split continue as one.
            if message.role == .assistant, !message.isWake, folded.last?.role == .assistant {
                folded[folded.count - 1].blocks += message.blocks
            } else {
                folded.append(message)
            }
        }
        return folded
    }
}
