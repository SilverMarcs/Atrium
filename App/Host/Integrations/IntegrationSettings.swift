import Foundation
import Observation

/// What Settings → Integrations turns on for the agents this Mac runs, the
/// permission mode Settings → Agents starts new chats in, how long Settings →
/// General snoozes a swiped task, and whether the host shows in the menu bar,
/// as the host keeps them. Each
/// integration decides which of Diffs’ tools the agents this Mac runs get, at once.
@MainActor
@Observable
@dynamicMemberLookup
final class IntegrationSettings {
    var values: HostSettings {
        didSet { if values != oldValue { save(changedFrom: oldValue) } }
    }

    subscript<Value>(dynamicMember key: WritableKeyPath<HostSettings, Value>) -> Value {
        get { values[keyPath: key] }
        set { values[keyPath: key] = newValue }
    }

    @ObservationIgnored private let defaults: UserDefaults

    private static let switches: [(key: String, value: WritableKeyPath<HostSettings, Bool>)] = [
        ("integrations.orchestrator.enabled", \.isOrchestratorEnabled),
        ("integrations.visualizations.enabled", \.isVisualizationsEnabled),
        ("integrations.browser.enabled", \.isBrowserEnabled),
        ("integrations.simulator.enabled", \.isSimulatorEnabled),
        ("integrations.secretRequests.enabled", \.isSecretRequestsEnabled),
        ("host.isShownInMenuBar", \.isShownInMenuBar),
    ]
    private static let textGenerationKey = "agents.textGenerationModel"
    private static let permissionModeKey = "agents.defaultPermissionMode"
    private static let snoozeKey = "tasks.defaultSnooze"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var values = HostSettings()
        for (key, value) in Self.switches {
            if let saved = defaults.object(forKey: key) as? Bool { values[keyPath: value] = saved }
        }
        if let model = defaults.data(forKey: Self.textGenerationKey).flatMap({ try? JSONDecoder().decode(TextGenerationModel.self, from: $0) }) {
            values.textGenerationModel = model
        }
        if let mode = defaults.string(forKey: Self.permissionModeKey).flatMap(PermissionMode.init(rawValue:)) {
            values.defaultPermissionMode = mode
        }
        if let snooze = defaults.string(forKey: Self.snoozeKey).flatMap(SnoozeDuration.init(rawValue:)) { values.defaultSnooze = snooze }
        self.values = values
    }

    /// Only what changed, so a setting left alone keeps following its default.
    private func save(changedFrom old: HostSettings) {
        for (key, value) in Self.switches where values[keyPath: value] != old[keyPath: value] {
            defaults.set(values[keyPath: value], forKey: key)
        }
        if values.textGenerationModel != old.textGenerationModel {
            defaults.set(try? JSONEncoder().encode(values.textGenerationModel), forKey: Self.textGenerationKey)
        }
        if values.defaultPermissionMode != old.defaultPermissionMode {
            defaults.set(values.defaultPermissionMode.rawValue, forKey: Self.permissionModeKey)
        }
        if values.defaultSnooze != old.defaultSnooze { defaults.set(values.defaultSnooze.rawValue, forKey: Self.snoozeKey) }
    }
}
