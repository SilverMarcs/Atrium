import Foundation

extension AppModel {
    /// Lists a pull request's changes in the Git tab of its chat's project.
    func review(_ pullRequest: PullRequest, of item: HostTask) {
        guard let local = pullRequest.local, let workspaceID = item.task.workspaceID,
              let project = project(WorkspaceRef(hostID: item.host.id, workspaceID: workspaceID)) else { return }
        project.git.showReview(GitReview.Target(
            subject: .pullRequest(taskID: item.task.id, url: pullRequest.url),
            repository: local.repository
        ))
        showInspector(.git, in: project)
    }

    /// The chat's pull request a link goes to, such as its page or one of its
    /// tabs, when it's checked out here to review.
    func reviewablePullRequest(at url: URL, in item: HostTask) -> PullRequest? {
        let task = item.host.task(item.task.id) ?? item.task
        return task.pullRequests.first { $0.local != nil && $0.isLinked(by: url) }
    }
}

extension PullRequest {
    /// Whether `url` goes to this pull request on GitHub, as
    /// github.com/owner/name/pull/12 followed by anything.
    func isLinked(by url: URL) -> Bool {
        guard url.isWebPage, url.host()?.lowercased() == self.url.host()?.lowercased() else { return false }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 4, parts[2] == "pull", Int(parts[3]) == number else { return false }
        return "\(parts[0])/\(parts[1])".lowercased() == repository.lowercased()
    }
}
