import Foundation

nonisolated struct WireTasksSnapshot: Codable, Sendable, Equatable {
    var tasks: [WireTask]
    var workspaces: [WireWorkspace]
    var providers: [WireProvider]
    /// Whether the host is reloading its tasks from their providers.
    var isRefreshing: Bool = false
    /// How long swiping a task snoozes it, as set on the host.
    var snoozeDuration: SnoozeDuration = .default
    /// The host's CPU is saturated, so its agents' work runs at lower priority.
    var isOverloaded: Bool = false

    private enum CodingKeys: String, CodingKey {
        case tasks, workspaces, providers, isRefreshing, snoozeDuration, snoozeIndefinitely, isOverloaded
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tasks = try container.decode(LossyRows<WireTask>.self, forKey: .tasks).values
        workspaces = try container.decode(LossyRows<WireWorkspace>.self, forKey: .workspaces).values
        providers = try container.decode(LossyRows<WireProvider>.self, forKey: .providers).values
        isRefreshing = try container.decodeIfPresent(Bool.self, forKey: .isRefreshing) ?? false
        snoozeDuration = container.lenient(.snoozeIndefinitely, or: false)
            ? .indefinite : container.lenient(.snoozeDuration, or: .default)
        isOverloaded = container.lenient(.isOverloaded, or: false)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(tasks, forKey: .tasks)
        try container.encode(workspaces, forKey: .workspaces)
        try container.encode(providers, forKey: .providers)
        try container.encode(isRefreshing, forKey: .isRefreshing)
        if isOverloaded { try container.encode(true, forKey: .isOverloaded) }
        // Older clients reject the whole task list for an unfamiliar duration.
        if snoozeDuration == .indefinite {
            try container.encode(true, forKey: .snoozeIndefinitely)
        } else {
            try container.encode(snoozeDuration, forKey: .snoozeDuration)
        }
    }

    init(
        tasks: [WireTask], workspaces: [WireWorkspace], providers: [WireProvider], isRefreshing: Bool = false,
        snoozeDuration: SnoozeDuration = .default, isOverloaded: Bool = false
    ) {
        self.tasks = tasks
        self.workspaces = workspaces
        self.providers = providers
        self.isRefreshing = isRefreshing
        self.snoozeDuration = snoozeDuration
        self.isOverloaded = isOverloaded
    }
}
