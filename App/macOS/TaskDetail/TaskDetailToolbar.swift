import SwiftUI

/// The Mac toolbar of a task's detail view, for the chat or whichever tab of
/// the chat area shows in its place.
struct TaskDetailToolbar: ToolbarContent {
    let item: HostTask
    let shown: StageTab?
    @Environment(AppModel.self) private var app

    /// What shows decides the items before the chat's own buttons, which
    /// stay at the trailing edge whatever shows, so they're the same items
    /// throughout.
    var body: some ToolbarContent {
        // New Chat, or back to the chat a side chat or subagent works for,
        // then back and forward through the tab shown: items of their own,
        // there throughout, as NSToolbar makes an item again when what it
        // holds changes shape. In the navigation style the pair stays before
        // the title; a plain control group lands after it.
        ToolbarItem(placement: .navigation) {
            TaskLeadingButton(item: item)
        }
        ToolbarItem(placement: .navigation) {
            ControlGroup {
                Button("Back", systemImage: "chevron.left") { shown?.goBack() }
                    .disabled(shown?.canGoBack != true)
                    .help("Back")
                Button("Forward", systemImage: "chevron.right") { shown?.goForward() }
                    .disabled(shown?.canGoForward != true)
                    .help("Forward")
            }
            .controlGroupStyle(.navigation)
        }
        if let shown {
            StageToolbar(tab: shown)
        } else if app.stageTabs.isEmpty, !app.newTabKinds.isEmpty {
            // Until the strip shows, with its own + after the tabs.
            ToolbarItem {
                NewTabButton()
            }
        }
        if hasChatButtons, hasShownItems {
            ToolbarSpacer(.fixed)
        }
        chatButtons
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
        // A side chat opened on its own, as from an alert, rather than in its chat's tab.
        if item.task.isSideChat {
            ToolbarItem {
                NewSideChatButton(sideChat: item) { app.selection = $0 }
            }
        }
    }

    private var hasChatButtons: Bool {
        !item.task.pullRequests.isEmpty || item.hasSubagents || item.task.isSideChat
    }

    /// Whether what shows puts items of its own before the chat's buttons.
    private var hasShownItems: Bool {
        switch shown {
        case .sideChat(let sideChat): sideChat.item != nil
        case .editor, .browser: true
        case nil: app.stageTabs.isEmpty && !app.newTabKinds.isEmpty
        }
    }
}

/// New Chat, or the way back to the chat a side chat or subagent works for.
private struct TaskLeadingButton: View {
    let item: HostTask
    @Environment(AppModel.self) private var app

    var body: some View {
        if let parent = item.parent {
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
