import Foundation

enum SourceControlPrompt {
    case publish(GitRepositoryStatus)
    case removeWorktree(GitWorktreeInfo, GitRepositoryStatus)

    var title: String {
        switch self {
        case .publish: "Publish Branch?"
        case .removeWorktree: "Remove Worktree?"
        }
    }

    var message: String {
        switch self {
        case .publish(let status):
            "Push “\(status.shownBranch)” to the remote and set its upstream?"
        case .removeWorktree(let worktree, _):
            if worktree.branch == nil {
                "Remove the folder at \(worktree.path.path(percentEncoded: false))? Detached commits may become unreachable."
            } else {
                "Remove the folder at \(worktree.path.path(percentEncoded: false))? The branch will be kept."
            }
        }
    }

    var confirmTitle: String {
        switch self {
        case .publish: "Publish"
        case .removeWorktree: "Remove"
        }
    }

    var isDestructive: Bool {
        if case .removeWorktree = self { true } else { false }
    }
}
