import Foundation

/// The actions and labels used by the Mac activity menu and by each
/// presentation of the iOS More menu. Excludes volatile fields like updatedAt.
@MainActor
struct TaskMenu {
    struct Subagent: Identifiable, Equatable {
        let id: TaskRef
        let title: String
        let status: AgentThreadStatus
        let detail: String
    }

    let host: HostClient
    let id: TaskRef
    let workspaceID: UUID?
    let pullRequests: [PullRequest]
    private let namesRepository: Bool
    let runningCount: Int
    let canStartSideChat: Bool
    let sideChatID: String?
    let sideChatTitle: String?
    /// The subagents still working or waiting for an answer, then the rest,
    /// each newest first.
    let workingSubagents: [Subagent]
    let finishedSubagents: [Subagent]

    var subagents: [Subagent] { workingSubagents + finishedSubagents }

    init(_ item: HostTask) {
        host = item.host
        id = item.id
        workspaceID = item.task.workspaceID
        pullRequests = item.task.pullRequests
        namesRepository = Set(pullRequests.map(\.repository)).count > 1
        runningCount = item.runningCount
        canStartSideChat = item.task.actions.contains(.sideChat)
        let sideChat = item.sideChat
        sideChatID = sideChat?.id
        sideChatTitle = sideChat?.title
        let subagents = item.subagents.map { task in
            let agent = HostTask(host: item.host, task: task)
            return Subagent(id: agent.id, title: task.title, status: task.status,
                            detail: "\(task.status.rawValue) · \(agent.subagentDetail)")
        }
        workingSubagents = subagents.filter(\.status.isWorking)
        finishedSubagents = subagents.filter { !$0.status.isWorking }
    }

    /// Include the repository when the same PR number could occur twice.
    func pullRequestLabel(_ request: PullRequest) -> (title: String, detail: String) {
        let detail = namesRepository ? "\(request.repositoryName) · \(request.detail)" : request.detail
        return ("\(request.numberText) \(request.title)", detail)
    }

    var copyLinksTitle: String { pullRequests.count > 1 ? "Copy Links" : "Copy Link" }

    func copyLinks() {
        Pasteboard.copy(pullRequests.map(\.url.absoluteString).joined(separator: "\n"))
    }
}
