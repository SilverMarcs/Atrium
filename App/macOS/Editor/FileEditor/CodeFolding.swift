import Foundation

struct FoldRegion: Equatable {
    let startLine: Int // 1-based
    let endLine: Int   // 1-based, inclusive (the closing brace line)
    let closing: String // text shown after the ellipsis when folded (e.g. "}", "*/")
}

final class FoldingManager {
    private(set) var regions: [FoldRegion] = []
    private(set) var foldedStartLines: Set<Int> = []
    private var regionsByStartLine: [Int: FoldRegion] = [:]

    /// Line start UTF-16 offsets, the units of the text view's ranges, for fast line number lookup
    private(set) var lineStarts: [Int] = [0]

    func recompute(for text: String) {
        (lineStarts, regions) = Self.scan(text)
        regionsByStartLine = Dictionary(regions.map { ($0.startLine, $0) }, uniquingKeysWith: { _, last in last })

        // Prune any folded lines whose regions no longer exist
        foldedStartLines = foldedStartLines.filter { regionsByStartLine[$0] != nil }
    }

    func isFoldable(_ line: Int) -> Bool { regionsByStartLine[line] != nil }
    func isFolded(_ line: Int) -> Bool { foldedStartLines.contains(line) }

    func region(startingAt line: Int) -> FoldRegion? { regionsByStartLine[line] }

    func toggleFold(_ line: Int) {
        if foldedStartLines.contains(line) {
            foldedStartLines.remove(line)
        } else if regionsByStartLine[line] != nil {
            foldedStartLines.insert(line)
        }
    }

    /// Whether this line is hidden (inside a folded region but not the start line).
    func isLineHidden(_ line: Int) -> Bool {
        for startLine in foldedStartLines {
            guard let region = regionsByStartLine[startLine] else { continue }
            if line > region.startLine && line <= region.endLine { return true }
        }
        return false
    }

    /// 1-based line number for a character index, using binary search.
    func lineNumber(forCharacterIndex index: Int) -> Int {
        var lo = 0, hi = lineStarts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if lineStarts[mid] <= index { lo = mid } else { hi = mid - 1 }
        }
        return lo + 1
    }

    // MARK: - Detection

    /// Detects fold regions from brace matching, skipping braces inside strings and comments.
    static func detectFoldRegions(in text: String) -> [FoldRegion] { scan(text).regions }

    /// The text's line starts and fold regions, found in one pass over its
    /// UTF-16 units, which a text view's string already holds. Splitting it
    /// into lines and then characters took over half a second on every
    /// typing pause in a 50,000-line file.
    private static func scan(_ text: String) -> (lineStarts: [Int], regions: [FoldRegion]) {
        let string = text as NSString
        let length = string.length
        var lineStarts = [0]
        var regions: [FoldRegion] = []
        var braceStack: [Int] = [] // line numbers of unmatched '{'
        var inBlockComment = false
        var blockCommentStart: Int?
        var inString = false
        var stringDelimiter: unichar = 0x22
        var lineNumber = 1
        let newline: unichar = 0x0A, slash: unichar = 0x2F, star: unichar = 0x2A, backslash: unichar = 0x5C
        withUnsafeTemporaryAllocation(of: unichar.self, capacity: length) { units in
            guard let base = units.baseAddress, length > 0 else { return }
            string.getCharacters(base, range: NSRange(location: 0, length: length))
            var i = 0
            while i < length {
                let c = base[i]
                if c == newline { lineNumber += 1; i += 1; lineStarts.append(i); continue }
                let next: unichar = i + 1 < length ? base[i + 1] : 0

                if inBlockComment {
                    if c == star && next == slash {
                        inBlockComment = false
                        if let start = blockCommentStart, lineNumber > start + 1 {
                            regions.append(FoldRegion(startLine: start, endLine: lineNumber, closing: "*/"))
                        }
                        blockCommentStart = nil
                        i += 2; continue
                    }
                    i += 1; continue
                }

                if inString {
                    // An escape never takes the line break: the line ends there.
                    if c == backslash { i += next == newline ? 1 : 2; continue }
                    if c == stringDelimiter { inString = false }
                    i += 1; continue
                }

                if c == slash && next == slash {
                    while i < length && base[i] != newline { i += 1 }
                    continue
                }
                if c == slash && next == star {
                    inBlockComment = true; blockCommentStart = lineNumber; i += 2; continue
                }
                if c == 0x22 || c == 0x27 || c == 0x60 { // " ' `
                    inString = true; stringDelimiter = c; i += 1; continue
                }

                if c == 0x7B { // {
                    braceStack.append(lineNumber)
                } else if c == 0x7D, let openLine = braceStack.popLast(), lineNumber > openLine { // }
                    regions.append(FoldRegion(startLine: openLine, endLine: lineNumber, closing: "}"))
                }

                i += 1
            }
        }
        return (lineStarts, regions.sorted { $0.startLine < $1.startLine })
    }
}
