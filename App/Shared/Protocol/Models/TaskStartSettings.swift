/// Settings inherited by a blank conversation, independently of its history.
nonisolated struct TaskStartSettings: Codable, Sendable, Hashable {
    /// T3 can inherit a previous selection when the project has no default.
    var sourceThreadID: String?
    var model: String?
    var reasoningEffort: String?
    var isFastMode: Bool?
    var permissionMode: PermissionMode?
}
