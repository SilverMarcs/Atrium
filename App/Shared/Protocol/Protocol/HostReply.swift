import Foundation

nonisolated enum HostReply: Codable, Sendable {
    case done
    case reconnect
    case failed(message: String)
    case paired(token: String)
    /// The task a compose, fork or side chat created.
    case task(id: String)
    case dictation(text: String)
    case draft(WireTask)
    case search([ThreadSearchHit])
    case skills([AgentSkill])
    /// Restores a scratchpad draft with its original attachments.
    case queuedPrompt(text: String, images: [Data])
    case workspace(id: UUID)
    case command(id: UUID)
    case icon(data: Data)
    case page(html: String)
    case assistantMarkdown([String], incomplete: Bool)
    case steps([TranscriptBlock])
    /// Encoded image data, in the file's own format when it's one clients show.
    case image(data: Data)
    /// Part of an audio or video file: the bytes asked for, or fewer at its
    /// end, its whole length, and its type as a uniform type identifier.
    case mediaRange(data: Data, totalLength: Int64, contentType: String)
    case git(GitReply)
    case files(FileReply)
    case pullRequest(PullRequestDetails)
    /// A reply this client doesn't know, from a newer host.
    case unknown

    static let unsupported = HostReply.failed(message: "Your host doesn’t support this. Update Diffs on it.")
    static let hostOnly = HostReply.failed(message: "This can only be done on the host itself.")
}
