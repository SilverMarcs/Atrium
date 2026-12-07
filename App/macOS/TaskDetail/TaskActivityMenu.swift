import SwiftUI

/// What the chat has going on beside it, in one toolbar menu: its pull
/// requests, subagents, side chat and running commands, each opening in its
/// inspector tab. Only what the chat has shows, each in its own section;
/// badged with how many subagents and commands are still running.
struct TaskActivityMenu: View {
    let item: HostTask
    @Environment(AppModel.self) private var app

    var body: some View {
        Menu("Activity", systemImage: "ellipsis") {
            Group {
                if !item.task.pullRequests.isEmpty {
                    Section("Pull Requests") {
                        PullRequestButtons(item: item)
                    }
                }
                if item.hasSubagents {
                    Section("Subagents") {
                        SubagentButtons(item: item) { app.selection = $0 }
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
                if item.showsRunningCommands {
                    Section {
                        Button {
                            app.openNewTab(.commands)
                        } label: {
                            MenuItemLabel(text: NewTabKind.commands.title, detail: "\(item.runningCount) running",
                                          icon: Image(systemName: NewTabKind.commands.systemImage))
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

extension HostTask {
    /// Whether the Activity menu has anything to show for the chat.
    var hasActivity: Bool {
        !task.pullRequests.isEmpty || hasSubagents || sideChat != nil || showsRunningCommands
    }

    /// Whether the menu lists running commands: only for a chat in a
    /// project, as only a project has a Commands tab.
    fileprivate var showsRunningCommands: Bool {
        task.workspaceID != nil && runningCount > 0
    }
}
