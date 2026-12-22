import SwiftUI

#if os(macOS)
/// Each pull request opens in a tab, with actions to copy or open all links.
struct PullRequestButtons: View {
    let item: TaskMenu
    private var pullRequests: [PullRequest] { item.pullRequests }
    @Environment(AppModel.self) private var app

    var body: some View {
        ForEach(pullRequests) { pullRequest in
            Button {
                if let task = app.hosts.task(item.id) {
                    app.openPullRequest(pullRequest, of: task)
                }
            } label: {
                let label = item.pullRequestLabel(pullRequest)
                MenuItemLabel(text: label.title, detail: label.detail, icon: Image(pullRequest.icon))
            }
        }
        // Mac menus leave out item icons unless asked for.
        .labelStyle(.titleAndIcon)

        Divider()
        Button(item.copyLinksTitle, systemImage: "link", action: item.copyLinks)
            .labelStyle(.titleAndIcon)
        Button(pullRequests.count > 1 ? "Open All on GitHub" : "Open on GitHub", systemImage: "arrow.up.right") {
            item.host.openOnGitHub(pullRequests, of: item.id.taskID)
        }
        .labelStyle(.titleAndIcon)
    }
}

#endif

extension HostClient {
    /// Opens pull requests of the chat `taskID` on GitHub, telling the host
    /// so their badges are read again on the way back. With the system
    /// rather than the view's `openURL`, which a chat sends to its own tab.
    func openOnGitHub(_ pullRequests: [PullRequest], of taskID: String) {
        // Best effort, since opening GitHub can put Diffs in the background.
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
