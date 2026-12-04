import SwiftUI

/// What the + opens in the chat area.
enum NewTabKind: CaseIterable, Identifiable {
    case browser
    case sideChat
    case simulator

    var id: Self { self }

    var title: String {
        switch self {
        case .browser: "New Browser Tab"
        case .sideChat: "Side Chat"
        case .simulator: "Simulator"
        }
    }

    var systemImage: String {
        switch self {
        case .browser: "globe"
        case .sideChat: "bubble.left.and.bubble.right"
        case .simulator: "iphone"
        }
    }
}

/// The + for a new tab: a menu of every kind, the ones the chat can't open
/// right now dimmed, so each kind is always where it's looked for.
struct NewTabButton: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let available = app.newTabKinds
        Menu("New Tab", systemImage: "plus") {
            ForEach(NewTabKind.allCases) { kind in
                Button(kind.title, systemImage: kind.systemImage) { app.openNewTab(kind) }
                    .disabled(!available.contains(kind))
            }
            // Mac menus leave out item icons unless asked.
            .labelStyle(.titleAndIcon)
        }
        .menuIndicator(.hidden)
        .help("New Tab")
    }
}
