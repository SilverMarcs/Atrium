import SwiftUI

/// What the chat has going on beside it, in one toolbar menu: its pull
/// requests, its project's uncommitted and unpushed changes, its subagents,
/// side chat and its project's commands, each opening in its inspector tab.
/// Only what the chat has shows, each in its own section; badged with how
/// many subagents and commands are still running.
struct TaskActivityMenu: View {
    let item: HostTask
    let project: Project?
    @Environment(AppModel.self) private var app

    var body: some View {
        Menu("Activity", systemImage: "ellipsis") {
            Group {
                if !item.task.pullRequests.isEmpty {
                    Section("Pull Requests") {
                        PullRequestButtons(item: item)
                    }
                }
                if let repositories = project?.git.unsettledRepositories, !repositories.isEmpty {
                    Section("Changes") {
                        ForEach(repositories) { status in
                            Button {
                                app.openNewTab(.changes)
                            } label: {
                                MenuItemLabel(text: status.name, detail: status.menuDetail,
                                              icon: Image(systemName: NewTabKind.changes.systemImage))
                            }
                        }
                    }
                }
                if item.hasSubagents {
                    Section("Subagents") {
                        SubagentMenuButtons(item: item) { app.selection = $0 }
                    }
                }
                if let sideChat = item.sideChat {
                    Section {
                        Button {
                            app.openSideChat()
                        } label: {
                            MenuItemLabel(text: NewTabKind.sideChat.title, detail: sideChat.title,
                                          icon: Image(systemName: NewTabKind.sideChat.systemImage))
                        }
                    }
                }
                if let project, !project.commands.isEmpty {
                    Section("Commands") {
                        CommandMenuButtons(project: project, runningCount: item.runningCount) {
                            app.openNewTab(.commands)
                        }
                    }
                }
            }
            // Mac menus leave out item icons unless asked.
            .labelStyle(.titleAndIcon)
        }
        .badge(item.workingSubagents + item.runningCount)
        .menuIndicator(.hidden)
        .help("Activity")
    }
}

/// The subagents still working, then the finished ones in a menu of their
/// own, so the menu stays short however many the agent ran.
private struct SubagentMenuButtons: View {
    let item: HostTask
    let open: (TaskRef) -> Void

    var body: some View {
        let all = item.subagents
        let finished = all.filter { !$0.status.isWorking }
        SubagentButtons(item: item, subagents: all.filter(\.status.isWorking), open: open)
        if !finished.isEmpty {
            Menu {
                SubagentButtons(item: item, subagents: finished, open: open)
            } label: {
                Label("Finished (\(finished.count))", systemImage: Subagents.systemImage)
            }
        }
    }
}

/// The project's default command first, the others it can run in a menu of
/// their own, then the Commands tab, with how many are running.
private struct CommandMenuButtons: View {
    let project: Project
    let runningCount: Int
    let showAll: () -> Void

    var body: some View {
        let primary = project.defaultCommand.flatMap { $0.canToggle ? $0 : nil }
        let others = project.commands.filter { $0.canToggle && $0.id != primary?.id }
        if let primary {
            button(primary)
        }
        if !others.isEmpty {
            Menu {
                ForEach(others) { button($0) }
                    // A submenu doesn't take the menu's label style.
                    .labelStyle(.titleAndIcon)
            } label: {
                Label(primary == nil ? "Run Command" : "Other Commands", systemImage: "apple.terminal")
            }
        }
        Button(action: showAll) {
            MenuItemLabel(text: "Show Commands", detail: runningCount > 0 ? "\(runningCount) running" : nil,
                          icon: Image(systemName: NewTabKind.commands.systemImage))
        }
    }

    /// Runs the command, or stops it while it runs.
    private func button(_ command: WireCommand) -> some View {
        Button(command.isRunning ? "Stop \(command.title)" : "Run \(command.title)",
               systemImage: command.isRunning ? "stop.fill" : "play.fill") {
            project.toggle(command)
        }
    }
}

private extension GitRepositoryStatus {
    /// Under its name in the menu, a line each: "+12 −3 · 2 to push · 1 to
    /// pull", then its branch, which may be long. Plain, as a menu item's
    /// subtitle drops when its title has colors.
    var menuDetail: String {
        let counts = [
            isDirty ? LineCounts.string(added: uncommittedLines.added, removed: uncommittedLines.removed) : nil,
            unpushedCommits.isEmpty ? nil : "\(unpushedCommits.count) to push",
            remoteAheadCount > 0 ? "\(remoteAheadCount) to pull" : nil,
        ].compactMap(\.self)
        return "\(counts.joined(separator: " · "))\n\(shownBranch)"
    }
}

extension GitInspectorState {
    /// The repositories the Changes tab lists that have something to
    /// commit, push or pull.
    var unsettledRepositories: [GitRepositoryStatus] {
        listedRepositories.filter { $0.isDirty || !$0.isSynced }
    }
}

extension HostTask {
    /// Whether the Activity menu has anything to show for the chat. A
    /// project's commands count even before the chat's first prompt, and
    /// before they load, so the item isn't added as they arrive. Changes
    /// count while there are any, so the item comes and goes with them.
    func hasActivity(in project: Project?) -> Bool {
        project?.mayHaveCommands == true || project?.git.unsettledRepositories.isEmpty == false
            || !task.pullRequests.isEmpty || hasSubagents || sideChat != nil
    }
}
