import Foundation

extension HostTask {
    /// The status its row shows. Its subagents show on the task listed for
    /// them, as in its chat: waiting for an answer, or still running after
    /// the task's turn ends.
    var listedStatus: AgentThreadStatus {
        let needsInput = task.status != .waiting && host.tasks?.subagentsNeedInput(task.id) == true
        return needsInput ? .waiting : progressStatus
    }

    /// Its subagents still working or waiting for an answer.
    var workingSubagents: Int { host.tasks?.workingChildCount(of: task.id) ?? 0 }

    /// The task's status for its progress indicators in its chat and its
    /// list row, which stay up while its subagents work in the background
    /// after its own turn ends.
    var progressStatus: AgentThreadStatus {
        task.status.isWorking || workingSubagents == 0 ? task.status : .processing
    }

    /// Approvals and questions waiting on the task, then in the subagents
    /// below it at any depth, which come up with the task's own as those
    /// sessions aren't listed.
    var pendingRequests: [AgentInteraction] {
        task.interactions + (host.tasks?.descendants(of: task.id) ?? []).flatMap(\.interactions)
    }
}
