import Foundation

/// T3 review lines shared by the Mac editor and iOS hunk views.
nonisolated struct DiffFilePresentation: Codable, Sendable {
    let hunks: [DiffHunk]
    let counts: GitLineCounts
    let byteCount: Int
}

nonisolated struct DiffHunk: Codable, Sendable {
    let header: String
    let lines: [DiffHunkLine]
}

nonisolated struct DiffHunkLine: Codable, Sendable {
    let content: String
    let oldLineNumber: Int?
    let newLineNumber: Int?

    var kind: GitDiffLineKind? {
        if oldLineNumber == nil { return .added }
        if newLineNumber == nil { return .removed }
        return nil
    }
}

nonisolated enum GitDiffLineKind: Hashable, Sendable {
    case added
    case removed
}
