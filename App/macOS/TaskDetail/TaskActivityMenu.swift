import SwiftUI

/// What the chat has going on beside it, in one toolbar menu: its pull
/// requests, its project's uncommitted and unpushed changes, its subagents,
/// side chat and its project's commands, each opening in its inspector tab.
/// Only what the chat has shows, each in its own section; badged with how
/// many subagents, commands and saves are running or need attention.
struct TaskActivityMenu: View {
    let item: TaskMenu
    let project: Project?
    @Environment(AppModel.self) private var app

    @State private var showsSaves = false

    var body: some View {
        let saves = SaveActivity(for: item.id)
        Menu("Activity", systemImage: "ellipsis") {
            Group {
                if !saves.items.isEmpty {
                    Section {
                        Button(saves.title, systemImage: saves.icon) { showsSaves = true }
                    }
                }
                if !item.pullRequests.isEmpty {
                    Section("Pull Requests") {
                        PullRequestButtons(item: item)
                    }
                }
                if let repositories = project?.git.unsettledRepositories, !repositories.isEmpty {
                    Section("Changes") {
                        ForEach(repositories) { status in
                            Button {
                                app.openChanges(of: status)
                            } label: {
                                MenuItemLabel(text: status.name, detail: status.menuDetail,
                                              icon: Image(systemName: NewTabKind.changes.systemImage))
                            }
                        }
                    }
                }
                if !item.subagents.isEmpty {
                    Section("Subagents") {
                        SubagentMenuButtons(item: item) { app.selection = $0 }
                    }
                }
                if let sideChatTitle = item.sideChatTitle {
                    Section {
                        Button {
                            app.openSideChat()
                        } label: {
                            MenuItemLabel(text: NewTabKind.sideChat.title, detail: sideChatTitle,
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
                Section {
                    Button("Copy Timeline Logs", systemImage: "doc.on.doc") { copyTimelineLogs() }
                }
            }
            // Mac menus leave out item icons unless asked.
            .labelStyle(.titleAndIcon)
        }
        .badge(item.workingSubagents.count + item.runningCount + saves.count)
        .menuIndicator(.hidden)
        .help("Activity")
        .popover(isPresented: $showsSaves) {
            SaveActivityDetails(ref: item.id)
        }
    }

    private func copyTimelineLogs() {
        var report = app.timelineLogs.report(for: item.id) ?? "Timeline unavailable"
        let tab: HostTask? = switch app.visibleStageTab {
        case .sideChat(let chat): chat.item
        case .subagents(let agents): agents.shown
        default: nil
        }
        if let tab, let tabReport = app.tabTimelineLogs.report(for: tab.id) {
            report += "\n\nChat tab\n" + tabReport
        }
        Pasteboard.copy(report)
    }
}

/// The subagents still working, then below a divider the finished ones in a
/// menu of their own, so the menu stays short however many the agent ran.
private struct SubagentMenuButtons: View {
    let item: TaskMenu
    let open: (TaskRef) -> Void

    var body: some View {
        let working = item.workingSubagents
        let finished = item.finishedSubagents
        SubagentButtons(subagents: working, open: open)
        if !working.isEmpty, !finished.isEmpty {
            Divider()
        }
        if !finished.isEmpty {
            Menu {
                SubagentButtons(subagents: finished, open: open)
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
        listedRepositories.filter(\.isUnsettled)
    }
}
