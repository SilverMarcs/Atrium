import SwiftUI

/// The Mac toolbar of a task's detail view, for the chat or, expanded, the
/// tab that shows in its place.
struct TaskDetailToolbar: ToolbarContent {
    let item: HostTask
    let shown: StageTab?
    let project: Project?
    @Environment(AppModel.self) private var app

    /// Mac load and chat activity stay together before the current tab's controls.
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
        let hasActivity = item.hasActivity(in: project) || MediaSaves.shared.hasActivity(for: item.id)
        let limited = app.throttledAgentProcesses
        if limited > 0 {
            ToolbarItem { AgentLoadButton(count: limited) }
        }
        if hasActivity {
            ToolbarItem {
                TaskActivityMenu(item: TaskMenu(item), project: project).id(item.id)
            }
        }
        if let shown {
            if hasActivity || limited > 0, shown.hasToolbarItems {
                ToolbarSpacer(.fixed)
            }
            StageToolbar(tab: shown)
        }
    }
}

private struct AgentLoadButton: View {
    let count: Int
    @State private var showing = false

    var body: some View {
        Button {
            showing.toggle()
        } label: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityLabel("Agent work is running at lower priority")
        }
        .help("Agent work is running at lower priority")
        .popover(isPresented: $showing) {
            VStack(alignment: .leading, spacing: 8) {
                Text("High CPU usage").font(.headline)
                Text(count == 1
                     ? "One agent process is running at lower priority to keep Diffs responsive."
                     : "\(count) agent processes are running at lower priority to keep Diffs responsive.")
                Text("Normal priority returns automatically when CPU usage drops.")
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: 260, alignment: .leading)
            .padding()
        }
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
            Button("Back", systemImage: "chevron.left") { browser.userActs { Task { try? await browser.goBack() } } }
                .disabled(!browser.canGoBack)
                .help("Back")
            Button("Forward", systemImage: "chevron.right") { browser.userActs { Task { try? await browser.goForward() } } }
                .disabled(!browser.canGoForward)
                .help("Forward")
        }
        .controlGroupStyle(.navigation)
    }
}
