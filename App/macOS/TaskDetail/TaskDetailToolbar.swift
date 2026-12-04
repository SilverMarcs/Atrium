import SwiftUI

/// The Mac toolbar of a task's detail view, for the chat or whichever tab of
/// the chat area shows in its place.
struct TaskDetailToolbar: ToolbarContent {
    let item: HostTask
    let shown: StageTab?
    @Environment(AppModel.self) private var app

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            TaskNavigationButtons(item: item, shown: shown)
        }
        if let shown {
            StageToolbar(tab: shown)
        } else {
            chatItems
        }
    }

    @ToolbarContentBuilder
    private var chatItems: some ToolbarContent {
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
        // A side chat opened on its own, as from an alert, rather than in its chat's tab.
        if item.task.isSideChat {
            ToolbarItem {
                NewSideChatButton(sideChat: item) { app.selection = $0 }
            }
        }
        // Until the strip shows, with its own + after the tabs: on its own,
        // after the chat's buttons.
        if app.stageTabs.isEmpty, !app.newTabKinds.isEmpty {
            if hasChatButtons { ToolbarSpacer(.fixed) }
            ToolbarItem {
                NewTabButton()
            }
        }
    }

    private var hasChatButtons: Bool {
        !item.task.pullRequests.isEmpty || item.hasSubagents || item.task.isSideChat
    }
}

/// The chat's leading toolbar button, or back and forward through the tab
/// shown. The same buttons for every kind of tab: NSToolbar makes the item
/// again whenever what it holds changes shape. A view rather than a control
/// group, which as an item group of its own lands after the title.
private struct TaskNavigationButtons: View {
    let item: HostTask
    let shown: StageTab?
    @Environment(AppModel.self) private var app

    var body: some View {
        if let shown {
            HStack(spacing: 0) {
                Button("Back", systemImage: "chevron.left") { shown.goBack() }
                    .disabled(!shown.canGoBack)
                    .help("Back")
                Button("Forward", systemImage: "chevron.right") { shown.goForward() }
                    .disabled(!shown.canGoForward)
                    .help("Forward")
            }
        } else if let parent = item.parent {
            TaskParentButton(parent: parent, hostID: item.host.id) { app.selection = $0 }
        } else if item.task.workspaceID != nil {
            Button("New Chat", systemImage: "square.and.pencil") { app.hosts.openNewChat() }
                .help("New Chat")
                .disabled(!app.hosts.canStartNewChat)
        }
    }
}

private extension StageTab {
    var canGoBack: Bool {
        switch self {
        case .editor(let tab): tab.canGoBack
        case .browser(let browser): browser.canGoBack
        case .sideChat: false
        }
    }

    var canGoForward: Bool {
        switch self {
        case .editor(let tab): tab.canGoForward
        case .browser(let browser): browser.canGoForward
        case .sideChat: false
        }
    }

    func goBack() {
        switch self {
        case .editor(let tab): tab.goBack()
        case .browser(let browser): Task { try? await browser.goBack() }
        case .sideChat: break
        }
    }

    func goForward() {
        switch self {
        case .editor(let tab): tab.goForward()
        case .browser(let browser): Task { try? await browser.goForward() }
        case .sideChat: break
        }
    }
}
