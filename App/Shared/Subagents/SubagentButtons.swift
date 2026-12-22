import SwiftUI

/// Subagents a task's agent ran as menu items, by default every one, finished or not, in `HostTask.subagents`
/// order, working first. They aren't listed, so this is where they're opened.
struct SubagentButtons: View {
    let item: HostTask
    let subagents: [WireTask]
    let open: (TaskRef) -> Void

    init(item: HostTask, subagents: [WireTask]? = nil, open: @escaping (TaskRef) -> Void) {
        self.item = item
        self.subagents = subagents ?? item.subagents
        self.open = open
    }

    var body: some View {
        ForEach(subagents) { button(for: $0) }
            // Mac menus leave out icons unless asked.
            .labelStyle(.titleAndIcon)
    }

    private func button(for subagent: WireTask) -> some View {
        Button {
            open(TaskRef(hostID: item.host.id, taskID: subagent.id))
        } label: {
            let agent = HostTask(host: item.host, task: subagent)
            MenuItemLabel(
                text: subagent.title,
                detail: "\(subagent.status.rawValue) · \(agent.subagentDetail)",
                icon: Image(systemName: Subagents.systemImage)
            )
        }
    }
}

extension HostTask {
    /// The subagents this task's agent ran: those still working first, then
    /// the rest, each newest first.
    var subagents: [WireTask] {
        let all = host.tasks?.children(of: task.id) ?? []
        return all.filter(\.status.isWorking) + all.filter { !$0.status.isWorking }
    }

    /// Who ran a subagent: its provider and model.
    var subagentDetail: String {
        [task.provider.name, task.modelSelection.modelName(using: host.models(for: task.provider))]
            .compactMap(\.self).joined(separator: " · ")
    }

    /// Whether this task's agent ran any subagents.
    var hasSubagents: Bool { !subagents.isEmpty }

    /// The side chat about this task's conversation, while it lasts.
    var sideChat: WireTask? { host.tasks?.sideChat(of: task.id) }

    /// Its subagents still working or waiting for an answer.
    var workingSubagents: Int { subagents.count(where: \.status.isWorking) }

    /// The task's status for its progress indicators in its chat and its
    /// list row, which stay up while its subagents work in the background
    /// after its own turn ends.
    var progressStatus: AgentThreadStatus {
        task.status.isWorking || workingSubagents == 0 ? task.status : .processing
    }

    /// The session a subagent works for, when it's listed.
    var parent: WireTask? { host.tasks?.parent(of: task) }

    /// Approvals and questions waiting on the task, then in the subagents
    /// below it at any depth, which come up with the task's own as those
    /// sessions aren't listed.
    var pendingRequests: [AgentInteraction] {
        task.interactions + (host.tasks?.descendants(of: task.id) ?? []).flatMap(\.interactions)
    }
}
