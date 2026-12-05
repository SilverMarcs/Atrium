import Foundation
import Observation

/// Which sessions belong to which, which ones a paired agent started,
/// the delegated turns still to report back and the updates still to pass
/// on, saved as they change so a restart loses neither the links nor a result. Task lists observe it to
/// list sessions under whoever started them.
@MainActor
@Observable
final class OrchestrationStore {
    /// The session whose agent started each session for its work, by task ID.
    var parents: [String: String] = [:] { didSet { save() } }
    /// The paired agent that started each session it started on its own, by task ID.
    var devices: [String: String] = [:] { didSet { save() } }
    /// Delegated turns not yet reported back, by the delegated session's task ID.
    var turns: [String: DelegatedTurn] = [:] { didSet { save() } }
    /// Updates from outside any session, such as a watched pull request's, waiting for their session to be free.
    var updates: [String: [RelayedMessage.Item]] = [:] { didSet { save() } }

    @ObservationIgnored private let file: URL
    @ObservationIgnored private var isSaveScheduled = false

    private nonisolated struct Contents: Codable {
        var parents: [String: String]
        var devices: [String: String]
        var turns: [String: DelegatedTurn]
        var updates: [String: [RelayedMessage.Item]]

        init(parents: [String: String], devices: [String: String], turns: [String: DelegatedTurn], updates: [String: [RelayedMessage.Item]]) {
            self.parents = parents
            self.devices = devices
            self.turns = turns
            self.updates = updates
        }

        /// Turns that can't be read, such as ones saved before turns named
        /// who asked for them, are dropped; the links are kept.
        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            parents = try container.decode([String: String].self, forKey: .parents)
            devices = try container.decode([String: String].self, forKey: .devices)
            turns = (try? container.decode([String: DelegatedTurn].self, forKey: .turns)) ?? [:]
            updates = (try? container.decode([String: [RelayedMessage.Item]].self, forKey: .updates)) ?? [:]
        }
    }

    init(file: URL) {
        self.file = file
        guard let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Contents.self, from: data) else { return }
        parents = saved.parents
        devices = saved.devices
        turns = saved.turns
        updates = saved.updates
    }

    /// Writes once the current change is through, however much it touched.
    private func save() {
        guard !isSaveScheduled else { return }
        isSaveScheduled = true
        Task {
            isSaveScheduled = false
            guard let data = try? JSONEncoder().encode(Contents(parents: parents, devices: devices, turns: turns, updates: updates)) else { return }
            try? data.write(to: file, options: .atomic)
        }
    }
}

/// One turn a session took on for another: from the prompt Atrium relayed to
/// it until its result reaches the session that asked, wherever the session
/// that took it on is listed.
nonisolated struct DelegatedTurn: Codable, Sendable {
    enum State: String, Codable, Sendable {
        /// The prompt reached the agent; its turn hasn't been seen yet.
        case sent
        /// The agent is on it, or waiting on work it started for it.
        case running
        /// Done, with its result waiting for the session that asked to be free.
        case finished
    }

    /// The session that asked for the turn, by task ID, which its result and questions go to.
    var requester: String
    var state: State = .sent
    /// How the turn ended, once it has.
    var outcome: AgentThreadStatus?
    /// The agent's final reply, once the turn ended.
    var result: String?
    /// Questions already passed on to the session that asked, by interaction ID.
    var askedIDs: Set<String> = []
}
