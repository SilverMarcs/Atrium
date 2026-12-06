import Foundation

extension AppModel {
    /// The chat's pull request a link goes to, such as its page or one of its tabs.
    func linkedPullRequest(at url: URL, in item: HostTask) -> PullRequest? {
        let task = item.host.task(item.task.id) ?? item.task
        return task.pullRequests.first { $0.isLinked(by: url) }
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
