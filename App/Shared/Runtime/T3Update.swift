import Foundation

/// Presentation events stay on the device running this T3 client.
nonisolated enum T3Event: Sendable {
    #if os(macOS)
    case preview(T3Preview)
    case previewList(T3Update.PreviewList)
    case devices(T3DeviceList)
    #endif
    case runtimeReady
    case tasks(WireTasksSnapshot)
    case sidebar(T3Sidebar)
    case transcript(taskID: String, page: T3TranscriptPage)
    case streamedMessages(taskID: String, messages: [TranscriptMessage])
    case transcriptUnavailable(taskID: String, message: String)
    case git(GitScope, repositories: [GitRepositoryStatus])
}

/// One decoder for the shared client's output, on every device.
nonisolated struct T3Update: Decodable {
    let id: UUID?
    let reply: HostReply?
    let failure: String?
    let reconnecting: Bool?
    let snapshot: WireTasksSnapshot?
    let sidebar: T3Sidebar?
    let commandEvent: HostEvent?
    private let transcript: String?
    private let page: T3TranscriptPage?
    private let streamedMessages: [TranscriptMessage]?
    private let error: String?
    private let git: Git?

    private struct Git: Decodable {
        let scope: GitScope
        let repositories: [GitRepositoryStatus]
    }

    var event: T3Event? {
        #if os(macOS)
        if let preview { return .preview(preview) }
        if let previewList { return .previewList(previewList) }
        if let devices { return .devices(devices) }
        #endif
        if let snapshot { return .tasks(snapshot) }
        if let sidebar { return .sidebar(sidebar) }
        if let git { return .git(git.scope, repositories: git.repositories) }
        guard let transcript else { return nil }
        if let page { return .transcript(taskID: transcript, page: page) }
        if let streamedMessages { return .streamedMessages(taskID: transcript, messages: streamedMessages) }
        if let error { return .transcriptUnavailable(taskID: transcript, message: error) }
        return nil
    }

    #if os(macOS)
    let version: String?
    let origin: URL?
    let environmentId: String?
    struct PreviewList: Decodable, Sendable {
        let threadId: String
        let sessions: [T3Preview]
        let newer: Set<String>
    }
    let previewList: PreviewList?
    let preview: T3Preview?
    let devices: T3DeviceList?
    struct Presence: Decodable { let connected: Set<String>? }
    let presence: Presence?
    struct Attention: Decodable {
        let id: String
        let body: String
    }
    let attention: Attention?
    #endif
}
