import Foundation

nonisolated extension Sequence<AgentModel> {
    func model(running model: String?) -> AgentModel? {
        guard let model else { return nil }
        return first { $0.id == model }
    }

    /// The permission modes a chat running a model can use: that model's, or
    /// any model's while the chat's model isn't known. Nil when the host doesn't say.
    func permissionModes(running model: String?) -> [PermissionMode]? {
        if let modes = self.model(running: model)?.permissionModes { return modes }
        let listed = compactMap(\.permissionModes)
        guard !listed.isEmpty else { return nil }
        return PermissionMode.allCases.filter { mode in listed.contains { $0.contains(mode) } }
    }
}
