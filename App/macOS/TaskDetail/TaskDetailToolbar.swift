import SwiftUI

/// The Mac toolbar of a task's detail view, for the chat or, expanded, the
/// tab that shows in its place.
struct TaskDetailToolbar: ToolbarContent {
    let item: HostTask
    let shown: StageTab?
    @Environment(AppModel.self) private var app

    /// The chat's own buttons come first whatever shows, so they're the same
    /// items throughout, then what the tab shown adds. Run and Collapse are
    /// the inspector's, which stay in the toolbar while the inspector is away.
    var body: some ToolbarContent {
        // On the chat, New Chat; on a page, back and forward through its
        // history; on a simulator, which one, in the title's place.
        ToolbarItem(placement: .navigation) {
            if case .browser(let browser)? = shown {
                BrowserNavigationButtons(browser: browser)
            } else if case .simulator(let simulator)? = shown {
                SimulatorToolbarPicker(tab: simulator)
            } else if shown == nil {
                TaskLeadingButton(item: item)
            }
        }
        chatButtons
        if let shown {
            if hasChatButtons, shown.hasToolbarItems {
                ToolbarSpacer(.fixed)
            }
            StageToolbar(tab: shown)
        }
    }

    @ToolbarContentBuilder
    private var chatButtons: some ToolbarContent {
        if !item.task.pullRequests.isEmpty {
            ToolbarItem {
                PullRequestMenu(item: item)
            }
        }
        if item.hasSubagents {
            ToolbarItem {
                SubagentMenu(item: item) { app.selection = $0 }
            }
        }
    }

    private var hasChatButtons: Bool {
        !item.task.pullRequests.isEmpty || item.hasSubagents
    }
}

/// New Chat.
private struct TaskLeadingButton: View {
    let item: HostTask
    @Environment(AppModel.self) private var app

    var body: some View {
        if item.task.workspaceID != nil {
            Button("New Chat", systemImage: "square.and.pencil") { app.hosts.openNewChat() }
                .help("New Chat")
                .disabled(!app.hosts.canStartNewChat)
        }
    }
}

/// Back and forward through a page's history, in the navigation style,
/// which stays before the title; a plain control group lands after it.
struct BrowserNavigationButtons: View {
    let browser: AgentBrowser

    var body: some View {
        ControlGroup {
            Button("Back", systemImage: "chevron.left") { Task { try? await browser.goBack() } }
                .disabled(!browser.canGoBack)
                .help("Back")
            Button("Forward", systemImage: "chevron.right") { Task { try? await browser.goForward() } }
                .disabled(!browser.canGoForward)
                .help("Forward")
        }
        .controlGroupStyle(.navigation)
    }
}
