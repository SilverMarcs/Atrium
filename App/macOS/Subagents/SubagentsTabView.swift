import SwiftUI

/// The Subagents tab: the chat's subagents as a list, with the chat of the
/// one picked in it beside it while expanded, or the two taking turns in the
/// inspector, a chat first. A chat with just one shows its chat alone.
struct SubagentsTabView: View {
    @Bindable var tab: SubagentsTab
    let project: Project?

    var body: some View {
        if tab.subagents.isEmpty {
            ContentUnavailableView(
                "No Subagents", systemImage: SubagentMenu.systemImage,
                description: Text("This chat's agent hasn't run any."))
        } else if !tab.showsList, let subagent = tab.shown {
            ChatTabView(item: subagent, project: project)
        } else {
            ListDetailLayout(showsDetail: $tab.showsDetail, listWidth: 200) {
                SubagentList(tab: tab)
            } detail: {
                if let subagent = tab.shown {
                    ChatTabView(item: subagent, project: project)
                } else {
                    ContentUnavailableView("No Subagent Selected", systemImage: SubagentMenu.systemImage)
                }
            }
        }
    }
}

/// The chat's subagents, the one whose chat shows beside the list selected.
/// While they take turns none is, so a click on any shows it.
private struct SubagentList: View {
    let tab: SubagentsTab
    @Environment(\.isStageExpanded) private var isExpanded

    var body: some View {
        List(selection: Binding {
            isExpanded ? tab.shown?.task.id : nil
        } set: { id in
            if let id { tab.show(id) }
        }) {
            ForEach(tab.subagents) { subagent in
                SubagentRow(item: HostTask(host: tab.host, task: subagent))
                    .tag(subagent.id)
            }
        }
        .scrollContentBackground(.hidden)
    }
}

/// A subagent in the list: a spinner while it works, or its status's symbol
/// in its color, then its title and who ran it.
private struct SubagentRow: View {
    let item: HostTask

    var body: some View {
        let status = item.task.status
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.task.title)
                    .lineLimit(2)
                Text(item.subagentDetail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } icon: {
            if status == .processing {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: status.systemImage)
                    .foregroundStyle(status.color)
            }
        }
        .padding(.vertical, 2)
    }
}
