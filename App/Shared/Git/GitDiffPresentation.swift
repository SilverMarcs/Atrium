import Foundation

struct GitDiffLineNumbers: Hashable {
    var old: Int?
    var new: Int?
}

/// A unified diff laid out for reading: its lines without the +/- markers,
/// with the kind and old and new numbers of each line.
struct GitDiffPresentation {
    var string: String
    var lineKinds: [Int: GitDiffLineKind]
    var lineNumbers: [Int: GitDiffLineNumbers]
    /// Blank lines standing in for the other column's extra lines, in one
    /// side of a side-by-side diff.
    var fillerLines: Set<Int> = []
    /// Each changed line's differing part from the line it replaced or
    /// replaces, in UTF-16 units.
    var inlineChanges: [Int: Range<Int>] = [:]

    init(_ diff: DiffFilePresentation) {
        let rows = diff.hunks.flatMap(\.lines)
        string = rows.map(\.content).joined(separator: "\n")
        lineKinds = [:]
        lineNumbers = [:]
        for (index, line) in rows.enumerated() {
            lineKinds[index + 1] = line.kind
            lineNumbers[index + 1] = .init(old: line.oldLineNumber, new: line.newLineNumber)
        }
        for row in SideBySideDiff.rows(of: lines, kind: \.kind) {
            guard let old = row.old, let new = row.new, old.kind != nil, new.kind != nil else { continue }
            let changes = InlineDiff.ranges(old: old.text, new: new.text)
            inlineChanges[old.number] = changes.old
            inlineChanges[new.number] = changes.new
        }
    }

    init(message: String) {
        self.string = message
        self.lineKinds = [:]
        self.lineNumbers = [:]
    }

    private init(column: Column) {
        self.string = column.lines.joined(separator: "\n")
        self.lineKinds = column.lineKinds
        self.lineNumbers = column.lineNumbers
        self.fillerLines = column.fillerLines
        self.inlineChanges = column.inlineChanges
    }

    /// The old file's column and the new file's, row for row, so the two
    /// can scroll together.
    func sideBySide() -> (old: GitDiffPresentation, new: GitDiffPresentation) {
        var oldSide = Column(), newSide = Column()
        for (index, row) in SideBySideDiff.rows(of: lines, kind: \.kind).enumerated() {
            oldSide.append(row.old, at: index + 1, from: self, number: { GitDiffLineNumbers(old: $0.old, new: nil) })
            newSide.append(row.new, at: index + 1, from: self, number: { GitDiffLineNumbers(old: nil, new: $0.new) })
        }
        return (GitDiffPresentation(column: oldSide), GitDiffPresentation(column: newSide))
    }

    /// One line of the text, numbered from one.
    private struct Line {
        var number: Int
        var text: String
        var kind: GitDiffLineKind?
    }

    private var lines: [Line] {
        string.split(separator: "\n", omittingEmptySubsequences: false).enumerated().map {
            Line(number: $0 + 1, text: String($1), kind: lineKinds[$0 + 1])
        }
    }

    private struct Column {
        var lines: [String] = []
        var lineKinds: [Int: GitDiffLineKind] = [:]
        var lineNumbers: [Int: GitDiffLineNumbers] = [:]
        var fillerLines: Set<Int> = []
        var inlineChanges: [Int: Range<Int>] = [:]

        /// Adds `line` as row `row`, keeping only this side's line number,
        /// or a blank when the other side has a line here and this one doesn't.
        mutating func append(_ line: Line?, at row: Int, from unified: GitDiffPresentation,
                             number: (GitDiffLineNumbers) -> GitDiffLineNumbers) {
            guard let line else {
                lines.append("")
                fillerLines.insert(row)
                return
            }
            lines.append(line.text)
            lineKinds[row] = line.kind
            lineNumbers[row] = unified.lineNumbers[line.number].map(number)
            inlineChanges[row] = unified.inlineChanges[line.number]
        }
    }
}
