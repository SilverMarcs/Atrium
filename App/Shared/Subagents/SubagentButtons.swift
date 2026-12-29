import SwiftUI

/// Subagents opening their own chats, each with its status icon: a progress
/// indicator while it works.
struct SubagentButtons: View {
    let subagents: [TaskMenu.Subagent]
    let open: (TaskRef) -> Void

    var body: some View {
        ForEach(subagents) { subagent in
            Button {
                open(subagent.id)
            } label: {
                MenuItemLabel(
                    text: subagent.title,
                    detail: subagent.detail,
                    icon: Image(systemName: subagent.status.systemImage)
                )
            }
        }
        // Mac menus leave out icons unless asked.
        .labelStyle(.titleAndIcon)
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
    var hasSubagents: Bool { host.tasks?.hasChildren(of: task.id) == true }

    /// The side chat about this task's conversation, while it lasts.
    var sideChat: WireTask? { host.tasks?.sideChat(of: task.id) }

    /// Its subagents still working or waiting for an answer.
    var workingSubagents: Int { host.tasks?.workingChildCount(of: task.id) ?? 0 }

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
