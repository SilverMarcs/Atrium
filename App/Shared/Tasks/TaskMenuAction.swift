import Foundation

/// An action offered on a task in the sidebar's menus and swipe actions.
nonisolated enum TaskMenuAction: Hashable, Sendable {
    case settle
    case restore
    /// Snoozes using the chosen T3 preset, or the first available one on swipe.
    case snooze(SnoozePreset?)
    case unsnooze
    /// Forks the chat with its own provider.
    case fork
    case rename
    case markRead
    case markUnread
    case delete
}
