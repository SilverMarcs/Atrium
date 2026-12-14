import SwiftUI

/// The Pull Requests tab: the chat's pull requests as a list, with the page
/// of the one picked in it beside it while expanded, or the two taking turns
/// in the inspector, a page first. A chat with just one shows its page alone.
struct PullRequestsTabView: View {
    @Bindable var tab: PullRequestsTab
    let project: Project?

    var body: some View {
        if tab.pullRequests.isEmpty {
            ContentUnavailableView(
                "No Pull Requests", systemImage: NewTabKind.pullRequests.systemImage,
                description: Text("None are linked to this chat."))
        } else if !tab.showsList, let pullRequest = tab.shown {
            page(pullRequest)
        } else {
            ListDetailLayout(showsDetail: $tab.showsDetail, listWidth: 200) {
                PullRequestList(tab: tab)
            } detail: {
                if let pullRequest = tab.shown {
                    page(pullRequest)
                } else {
                    ContentUnavailableView("No Pull Request Selected", systemImage: NewTabKind.pullRequests.systemImage)
                }
            }
        }
    }

    /// A pull request's page, its own each, so how one was left, such as
    /// showing its commits, doesn't carry over to another.
    private func page(_ pullRequest: PullRequest) -> some View {
        PullRequestPage(pullRequest: pullRequest, model: tab.model(for: pullRequest), project: project)
            .id(pullRequest.url)
    }
}

/// The chat's pull requests, the one whose page shows beside the list
/// selected. While they take turns none is, so a click on any shows it.
private struct PullRequestList: View {
    let tab: PullRequestsTab
    @Environment(\.isStageExpanded) private var isExpanded

    var body: some View {
        let pullRequests = tab.pullRequests
        // Numbers repeat across repositories, so each names its own when they're in several.
        let showsRepository = Set(pullRequests.map(\.repository)).count > 1
        List(selection: Binding {
            isExpanded ? tab.shown?.url : nil
        } set: { url in
            if let url { tab.show(url) }
        }) {
            ForEach(pullRequests) { pullRequest in
                PullRequestRow(pullRequest: pullRequest, showsRepository: showsRepository)
                    .tag(pullRequest.url)
            }
        }
        .scrollContentBackground(.hidden)
    }
}

/// A pull request in the list: its icon in its state's color, its number
/// and title, then how it stands, after its repository when the chat has
/// pull requests in several.
private struct PullRequestRow: View {
    let pullRequest: PullRequest
    let showsRepository: Bool

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(pullRequest.numberText + " " + pullRequest.title)
                    .lineLimit(2)
                Text(showsRepository ? "\(pullRequest.repositoryName) · \(pullRequest.detail)" : pullRequest.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } icon: {
            Image(pullRequest.icon)
                .foregroundStyle(pullRequest.tint)
        }
        .padding(.vertical, 2)
        .help(pullRequest.detail)
    }
}
