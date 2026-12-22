import SwiftUI

struct TaskMoreMenu: View {
    let host: HostClient
    let taskID: String
    let count: Int

    var body: some View {
        TaskMenuButton(host: host, taskID: taskID)
            .frame(width: 38, height: 44)
            .accessibilityValue(count > 0 ? "\(count) running" : "")
            .overlay(alignment: .topTrailing) {
                if count > 0 {
                    Text(count, format: .number)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 17, minHeight: 17)
                        .background(.red, in: Capsule())
                        .fixedSize()
                        .offset(x: 3, y: -4)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

/// Build the native menu once per opening. Replacing its contents while
/// tracking a selection dismisses the submenu, even for a status change.
private struct TaskMenuButton: UIViewRepresentable {
    let host: HostClient
    let taskID: String
    @Environment(\.openRoute) private var open

    final class Coordinator {
        var source: TaskMenuButton
        init(_ source: TaskMenuButton) { self.source = source }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: "ellipsis"), for: .normal)
        button.tintColor = .label
        button.accessibilityLabel = "More"
        button.showsMenuAsPrimaryAction = true
        button.menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { [coordinator = context.coordinator] complete in
                complete(coordinator.source.sections())
            }
        ])
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.source = self
    }

    private func sections() -> [UIMenuElement] {
        guard let task = host.displayedTask(taskID) else { return [] }
        let item = TaskMenu(HostTask(host: host, task: task))
        var sections: [UIMenuElement] = []
        if let lead = item.pullRequests.mostPressing {
            let requests = item.pullRequests
            let links = requests.map { request in
                let label = item.pullRequestLabel(request)
                return UIAction(title: label.title, subtitle: label.detail, image: UIImage(resource: request.icon)) { _ in
                    open(.pullRequest(item.id, url: request.url))
                }
            }
            let copy = UIAction(title: item.copyLinksTitle, image: UIImage(systemName: "link")) { _ in item.copyLinks() }
            let count = requests.count(where: \.isOpen)
            sections.append(group("Pull Requests", image: UIImage(resource: lead.icon), count: requests.count,
                                  activity: count > 0 ? "\(count) open" : nil,
                                  children: links + [UIMenu(options: .displayInline, children: [copy])]))
        }
        if let workspaceID = item.workspaceID {
            let workspace = WorkspaceRef(hostID: host.id, workspaceID: workspaceID)
            let title = host.scope(for: workspaceID).title ?? ""
            sections.append(UIMenu(title: title, options: .displayInline, children: [
                UIAction(title: "Files", image: UIImage(systemName: "folder")) { _ in open(.files(workspace)) },
                UIAction(title: "Changes", image: UIImage(systemName: "arrow.triangle.branch")) { _ in open(.sourceControl(workspace)) },
                UIAction(title: "Commands", image: UIImage(systemName: item.runningCount > 0 ? "terminal.fill" : "terminal")) { _ in
                    open(.commands(workspace, taskID: taskID))
                }
            ]))
        }
        if item.sideChatID != nil || item.canStartSideChat {
            let icon = item.sideChatID == nil ? "plus.bubble" : "plus.bubble.fill"
            let action = UIAction(title: "Side Chat", image: UIImage(systemName: icon)) { _ in
                if let side = host.tasks?.sideChat(of: taskID) {
                    open(.task(TaskRef(hostID: host.id, taskID: side.id)))
                } else if host.task(taskID)?.actions.contains(.sideChat) == true {
                    host.startSideChat(about: taskID) { open(.task($0)) }
                }
            }
            sections.append(UIMenu(options: .displayInline, children: [action]))
        }
        if !item.subagents.isEmpty {
            let image = UIImage(systemName: Subagents.systemImage)
            let agents = item.subagents.map { agent in
                UIAction(title: agent.title, subtitle: agent.detail, image: image) { _ in
                    if host.tasks?.contains(agent.id.taskID) == true { open(.task(agent.id)) }
                }
            }
            let working = item.workingSubagents
            sections.append(group("Subagents", image: image, count: agents.count,
                                  activity: working > 0 ? "\(working) working" : nil, children: agents))
        }
        return sections
    }

    /// A single item shows inline, several in a submenu with a summary.
    private func group(_ title: String, image: UIImage?, count: Int, activity: String?, children: [UIMenuElement]) -> UIMenu {
        if count == 1 { return UIMenu(title: title, options: .displayInline, children: children) }
        let summary = [activity, "\(count) total"].compactMap { $0 }.joined(separator: " · ")
        let menu = UIMenu(title: title, subtitle: summary, image: image, children: children)
        return UIMenu(options: .displayInline, children: [menu])
    }
}
