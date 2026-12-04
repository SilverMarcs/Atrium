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
        // On the chat, New Chat or back to the chat a side chat or subagent
        // works for; on a tab, back and forward through it instead. In the
        // navigation style the pair stays before the title; a plain control
        // group lands after it.
        if let shown {
            ToolbarItem(placement: .navigation) {
                ControlGroup {
                    Button("Back", systemImage: "chevron.left") { shown.goBack() }
                        .disabled(!shown.canGoBack)
                        .help("Back")
                    Button("Forward", systemImage: "chevron.right") { shown.goForward() }
                        .disabled(!shown.canGoForward)
                        .help("Forward")
                }
                .controlGroupStyle(.navigation)
            }
        } else {
            ToolbarItem(placement: .navigation) {
                TaskLeadingButton(item: item)
            }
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
    }

    private var hasChatButtons: Bool {
        !item.task.pullRequests.isEmpty || item.hasSubagents
    }

    /// Whether what shows puts items of its own before the chat's buttons.
    private var hasShownItems: Bool {
        switch shown {
        case .sideChat: false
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
