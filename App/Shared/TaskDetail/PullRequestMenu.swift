import SwiftUI

/// The pull requests linked to a task, in the Mac toolbar, with a tooltip for
/// the most pressing one.
struct PullRequestMenu: View {
    let item: HostTask
    private var pullRequests: [PullRequest] { item.task.pullRequests }

    var body: some View {
        if let lead = pullRequests.mostPressing {
            Menu("Pull Requests", image: lead.icon) {
                PullRequestButtons(item: item)
            }
            .foregroundStyle(lead.tint)
            #if os(macOS)
            .menuIndicator(.hidden)
            .help("\(lead.numberText): \(lead.detail)")
            #endif
        }
    }
}

/// One button for each pull request, opening it in a tab on the Mac and on
/// GitHub on iOS; then one copying their links, and on the Mac one opening
/// them on GitHub.
struct PullRequestButtons: View {
    let item: HostTask
    private var pullRequests: [PullRequest] { item.task.pullRequests }
    #if os(macOS)
    @Environment(AppModel.self) private var app
    #endif

    var body: some View {
        ForEach(pullRequests) { pullRequest in
            Button {
                #if os(macOS)
                app.openPullRequest(pullRequest, of: item)
                #else
                item.host.openOnGitHub([pullRequest], of: item.task.id)
                #endif
            } label: {
                PullRequestMenuLabel(pullRequest: pullRequest, in: pullRequests)
            }
        }
        // Mac menus leave out item icons unless asked for.
        .labelStyle(.titleAndIcon)

        Divider()
        Button(pullRequests.count > 1 ? "Copy Links" : "Copy Link", systemImage: "link") {
            Pasteboard.copy(pullRequests.map(\.url.absoluteString).joined(separator: "\n"))
        }
        .labelStyle(.titleAndIcon)
        #if os(macOS)
        // Not on iOS, which would open just the first: the app goes to the
        // background as Safari comes up, and the rest are dropped.
        Button(pullRequests.count > 1 ? "Open All on GitHub" : "Open on GitHub", systemImage: "arrow.up.right") {
            item.host.openOnGitHub(pullRequests, of: item.task.id)
        }
        .labelStyle(.titleAndIcon)
        #endif
    }
}

/// A pull request's menu item: its number and title, with its state, checks
/// and review beneath, and its repository when a task has pull requests in
/// several, since numbers repeat across them.
struct PullRequestMenuLabel: View {
    let pullRequest: PullRequest
    let namesRepository: Bool

    init(pullRequest: PullRequest, in pullRequests: [PullRequest]) {
        self.pullRequest = pullRequest
        namesRepository = Set(pullRequests.map(\.repository)).count > 1
    }

    var body: some View {
        MenuItemLabel(
            text: "\(pullRequest.numberText) \(pullRequest.title)",
            detail: namesRepository ? "\(pullRequest.repositoryName) · \(pullRequest.detail)" : pullRequest.detail,
            icon: Image(pullRequest.icon)
        )
    }
}

extension HostClient {
    /// Opens pull requests of the chat `taskID` on GitHub, telling the host
    /// so their badges are read again on the way back. With the system
    /// rather than the view's `openURL`, which a chat sends to its own tab.
    func openOnGitHub(_ pullRequests: [PullRequest], of taskID: String) {
        // Best effort, since opening GitHub can put Atrium in the background.
        Task { _ = try? await request(.openedPullRequest(taskID: taskID)) }
        for pullRequest in pullRequests {
            #if os(macOS)
            NSWorkspace.shared.open(pullRequest.url)
            #else
            UIApplication.shared.open(pullRequest.url)
            #endif
        }
    }
}
