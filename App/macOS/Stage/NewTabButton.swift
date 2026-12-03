import SwiftUI

/// What the + opens in the chat area.
enum NewTabKind: CaseIterable, Identifiable {
    case browser
    case sideChat

    var id: Self { self }

    var title: String {
        switch self {
        case .browser: "New Browser Tab"
        case .sideChat: "Side Chat"
        }
    }

    var systemImage: String {
        switch self {
        case .browser: "globe"
        case .sideChat: "bubble.left.and.bubble.right"
        }
    }
}

/// The + for a new tab: a plain button while the chat can open one kind,
/// a menu of them while it can open more.
struct NewTabButton: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let kinds = app.newTabKinds
        if kinds.count == 1, let kind = kinds.first {
            Button(kind.title, systemImage: "plus") { app.openNewTab(kind) }
                .help(kind.title)
        } else if !kinds.isEmpty {
            Menu("New Tab", systemImage: "plus") {
                ForEach(kinds) { kind in
                    Button(kind.title, systemImage: kind.systemImage) { app.openNewTab(kind) }
                }
                // Mac menus leave out item icons unless asked.
                .labelStyle(.titleAndIcon)
            }
            .menuIndicator(.hidden)
            .help("New Tab")
        }
    }
}
