import SwiftUI

/// Opens links in a chat's replies: one to one of the chat's pull requests
/// on its page, over the chat, as the Mac does; anything else as the app
/// otherwise opens links.
@MainActor
final class PullRequestLinkOpener {
    var item: HostTask?
    var openPullRequest: (TaskRef, URL) -> Void = { _, _ in }
    /// How the app opens other links.
    var openOther: OpenURLAction?

    /// One action for the chat's lifetime: a new one on every update would
    /// update every reply's Markdown view.
    private(set) lazy var action = OpenURLAction { [weak self] url in
        guard let self else { return .systemAction }
        if let item, let pullRequest = item.linkedPullRequest(at: url) {
            openPullRequest(item.id, pullRequest.url)
            return .handled
        }
        guard let openOther else { return .systemAction }
        openOther(url)
        return .handled
    }
}
