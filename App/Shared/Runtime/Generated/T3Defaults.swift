// Generated from T3 contracts by runtime/swift.ts. Run npm --prefix runtime run build.

nonisolated let t3OrchestrationProtocol = 2

nonisolated enum SendMode: String, Codable, Sendable, CaseIterable {
    case queue = "queue"
    case steer = "steer"
}

nonisolated enum T3ComposerDefaults {
    static let followUpBehavior = SendMode.steer
    static let imageMaxEdge = 2000
    static let imageMaxBytes = 10485760
    static let attachmentLimit = 100
    static let inputMaxCharacters = 120000
}
