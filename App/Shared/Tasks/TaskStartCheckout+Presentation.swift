extension TaskStartCheckout {
    var title: String {
        switch self {
        case .worktree: "Worktree"
        case .current: "Current Checkout"
        }
    }

    var symbolName: String {
        switch self {
        case .worktree: "folder.badge.plus"
        case .current: "folder"
        }
    }
}
