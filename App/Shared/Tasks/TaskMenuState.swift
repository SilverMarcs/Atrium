/// Labels and layout for the actions T3 made available on this row.
nonisolated struct TaskMenuState: Hashable, Sendable {
    let allowed: TaskActions
    var supportsDeletion: Bool { allowed.contains(.delete) }
    var settleAction: TaskMenuAction { allowed.contains(.restore) ? .restore : .settle }
    var snoozeAction: TaskMenuAction? {
        if allowed.contains(.unsnooze) { return .unsnooze }
        return allowed.contains(.snooze) ? .snooze(nil) : nil
    }
    var readAction: TaskMenuAction { allowed.contains(.markRead) ? .markRead : .markUnread }
}
