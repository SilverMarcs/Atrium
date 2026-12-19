import SwiftUI

/// What the inspector's overview and its + open.
enum NewTabKind: CaseIterable, Identifiable {
    case files
    case changes
    case pullRequests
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
        case .pullRequests: "Pull Requests"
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
        case .pullRequests: "arrow.triangle.pull"
        case .commands: "terminal"
        case .browser: "safari"
        case .simulator: "iphone"
        case .sideChat: "bubble.left.and.bubble.right"
        }
    }

    /// Keep the white symbol legible at the light end of the tile gradient.
    var tint: Color {
        switch self {
        case .files: Color(red: 0.08, green: 0.52, blue: 0.94)
        case .changes: Color(red: 0.94, green: 0.52, blue: 0.10)
        case .pullRequests: .purple // Unused: the overview shows each pull request.
        case .commands: .gray
        case .browser: Color(red: 0.06, green: 0.63, blue: 0.81)
        case .simulator: .indigo
        case .sideChat: Color(red: 0.12, green: 0.67, blue: 0.38)
        }
    }

    /// The kind's icon: Pull Requests draws GitHub's, the rest SF Symbols.
    var icon: Image {
        self == .pullRequests ? Image(.gitPullRequest) : Image(systemName: systemImage)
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
/// right now dimmed, so each kind is always where it's looked for. Pull
/// Requests opens on the chat's list of them, as Changes does on its repositories.
struct NewTabButton: View {
    /// The first section: the project's tools, with the chat's pull
    /// requests beside its changes.
    private static let project: [NewTabKind] = [.files, .changes, .pullRequests, .commands]

    @Environment(AppModel.self) private var app

    var body: some View {
        let available = app.newTabKinds
        Menu("New Tab", systemImage: "plus") {
            Group {
                Section {
                    ForEach(Self.project) { button(for: $0, enabled: available.contains($0)) }
                }
                Section {
                    ForEach(NewTabKind.tools) { kind in
                        if kind == .sideChat { Divider() }
                        button(for: kind, enabled: available.contains(kind))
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
        Button {
            app.openNewTab(kind)
        } label: {
            Label { Text(kind.title) } icon: { kind.icon }
        }
        .disabled(!enabled)
    }
}
