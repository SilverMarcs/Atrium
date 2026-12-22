import SwiftUI

/// The Subagents tab: the chat's subagents as a list, with the chat of the
/// one picked in it beside it while expanded, or the two taking turns in the
/// inspector. A chat with just one shows its chat alone.
struct SubagentsTabView: View {
    @Bindable var tab: SubagentsTab
    let project: Project?

    var body: some View {
        if tab.subagents.isEmpty {
            ContentUnavailableView(
                "No Subagents", systemImage: Subagents.systemImage,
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
                    ContentUnavailableView("No Subagent Selected", systemImage: Subagents.systemImage)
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

/// Keep the agent's identity on the left and its changing status on the right.
private struct SubagentRow: View {
    let item: HostTask

    var body: some View {
        let status = item.task.status
        HStack {
            Image(systemName: Subagents.systemImage)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.task.title)
                    .lineLimit(2)
                Text(item.subagentDetail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if status == .processing {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: status.systemImage)
                    .foregroundStyle(status.color)
                    .accessibilityLabel(status.rawValue)
            }
        }
        .padding(.vertical, 2)
    }
}
