import SwiftUI

/// What the inspector's overview and its + open.
enum NewTabKind: CaseIterable, Identifiable {
    case files
    case changes
    case commands
    case browser
    case simulator
    case sideChat

    var id: Self { self }

    /// The project's own tools, one tab each, rather than the chat's.
    static let project: [NewTabKind] = [.files, .changes, .commands]
    static let tools: [NewTabKind] = [.browser, .simulator, .sideChat]

    var title: String {
        switch self {
        case .files: "Files"
        case .changes: "Changes"
        case .commands: "Commands"
        case .browser: "Browser"
        case .simulator: "Simulator"
        case .sideChat: "Side Chat"
        }
    }

    var systemImage: String {
        switch self {
        case .files: "folder"
        case .changes: "arrow.triangle.branch"
        case .commands: "terminal"
        case .browser: "safari"
        case .simulator: "iphone"
        case .sideChat: "bubble.left.and.bubble.right"
        }
    }

    /// The tile's colour in the overview, as System Settings colours its icons.
    var tint: Color {
        switch self {
        case .files: .blue
        case .changes: .orange
        case .commands: .gray
        case .browser: .cyan
        case .simulator: .indigo
        case .sideChat: .green
        }
    }
}

extension StageTab {
    /// Which of the project's tools the tab is, if it's one.
    var projectKind: NewTabKind? {
        switch self {
        case .files: .files
        case .changes: .changes
        case .commands: .commands
        case .pullRequests, .subagents, .editor, .browser, .sideChat, .simulator: nil
        }
    }
}

/// The + for a new tab: a menu of every kind, the ones the chat can't open
/// right now dimmed, so each kind is always where it's looked for, then the
/// chat's pull requests.
struct NewTabButton: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let available = app.newTabKinds
        Menu("New Tab", systemImage: "plus") {
            Group {
                Section {
                    ForEach(NewTabKind.project) { button(for: $0, enabled: available.contains($0)) }
                }
                Section {
                    ForEach(NewTabKind.tools) { kind in
                        if kind == .sideChat { Divider() }
                        button(for: kind, enabled: available.contains(kind))
                    }
                }
                if let item = app.selectedTask, !item.task.pullRequests.isEmpty {
                    Section("Pull Requests") {
                        ForEach(item.task.pullRequests) { pullRequest in
                            Button {
                                app.openPullRequest(pullRequest, of: item)
                            } label: {
                                PullRequestMenuLabel(pullRequest: pullRequest, in: item.task.pullRequests)
                            }
                        }
                    }
                }
            }
            // Mac menus leave out item icons unless asked.
            .labelStyle(.titleAndIcon)
        }
        .menuIndicator(.hidden)
        .help("New Tab")
    }

    private func button(for kind: NewTabKind, enabled: Bool) -> some View {
        Button(kind.title, systemImage: kind.systemImage) { app.openNewTab(kind) }
            .disabled(!enabled)
    }
}
