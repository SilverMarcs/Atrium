import Foundation

nonisolated enum HostReply: Codable, Sendable {
    case done
    case failed(message: String)
    /// The task a compose, fork or side chat created.
    case task(id: String)
    case voiceOptions(options: [VoiceOption])
    case dictation(text: String)
    case draft(WireTask)
    case search([ThreadSearchHit])
    case skills([AgentSkill])
    case workspace(id: UUID)
    case command(id: UUID)
    case page(html: String, origin: URL? = nil)
    case asset(url: URL)
    case steps([TranscriptBlock])
    /// Encoded image data, in the file's own format when it's one clients show.
    case image(data: Data)
    case git(GitReply)
    case files(FileReply)
    case pullRequest(PullRequestDetails)
    /// A reply this client doesn't know, from a newer host.
    case unknown

    static let unsupported = HostReply.failed(message: "Your host doesn’t support this. Update Diffs on it.")
    static let hostOnly = HostReply.failed(message: "This can only be done on the host itself.")
}
