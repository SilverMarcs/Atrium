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

/// One button for each pull request, opening it on GitHub, with its state,
/// checks and review beneath its title, and its repository when they're in
/// several; then on the Mac one reviewing each's changes in the Git tab,
/// one copying their links, and one opening them all.
struct PullRequestButtons: View {
    let item: HostTask
    private var pullRequests: [PullRequest] { item.task.pullRequests }
    @Environment(\.openURL) private var openURL
    #if os(macOS)
    @Environment(AppModel.self) private var app
    #endif

    var body: some View {
        // Numbers repeat across repositories, so a task with pull requests in several names each one's.
        let namesRepository = Set(pullRequests.map(\.repository)).count > 1
        ForEach(pullRequests) { pullRequest in
            Button {
                reportPullRequestOpened()
                openURL(pullRequest.url)
            } label: {
                Label(pullRequest.menuTitle, image: pullRequest.icon)
                Text(namesRepository ? "\(pullRequest.repositoryName) · \(pullRequest.detail)" : pullRequest.detail)
            }
        }
        // Mac menus leave out item icons unless asked for.
        .labelStyle(.titleAndIcon)

        Divider()
        #if os(macOS)
        let reviewable = pullRequests.filter { $0.local != nil }
        ForEach(reviewable) { pullRequest in
            Button(reviewable.count > 1 ? "Review \(pullRequest.numberText)" : "Review Changes", systemImage: "text.magnifyingglass") {
                review(pullRequest)
            }
        }
        .labelStyle(.titleAndIcon)
        #endif
        Button(pullRequests.count > 1 ? "Copy Links" : "Copy Link", systemImage: "link") {
            Pasteboard.copy(pullRequests.map(\.url.absoluteString).joined(separator: "\n"))
        }
        .labelStyle(.titleAndIcon)
        #if os(macOS)
        // iOS opens just the first: the app goes to the background as Safari
        // comes up, and the rest are dropped.
        if pullRequests.count > 1 {
            Button("Open All", systemImage: "arrow.up.right") {
                reportPullRequestOpened()
                for pullRequest in pullRequests { openURL(pullRequest.url) }
            }
            .labelStyle(.titleAndIcon)
        }
        #endif
    }

    #if os(macOS)
    /// Lists a pull request's changes in the Git tab of the task's project.
    private func review(_ pullRequest: PullRequest) {
        guard let local = pullRequest.local, let workspaceID = item.task.workspaceID,
              let project = app.project(WorkspaceRef(hostID: item.host.id, workspaceID: workspaceID)) else { return }
        project.git.showReview(GitReview.Target(
            subject: .pullRequest(taskID: item.task.id, url: pullRequest.url),
            repository: local.repository
        ))
        app.showInspector(.git, in: project)
    }
    #endif

    private func reportPullRequestOpened() {
        // Best effort, since opening GitHub can put Atrium in the background.
        Task { _ = try? await item.host.request(.openedPullRequest(taskID: item.task.id)) }
    }
}
