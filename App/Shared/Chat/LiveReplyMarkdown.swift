import Foundation

/// A batch may stop after "**what" and deliver " comes next**" later.
/// Keep a simple unfinished bold span bold, without changing the transcript.
nonisolated enum LiveReplyMarkdown {
    static func display(_ source: String) -> String {
        let start = source.lastIndex(of: "\n").map { source.index(after: $0) } ?? source.startIndex
        let line = source[start...]
        guard let opening = line.range(of: "**", options: .backwards),
              opening.lowerBound == line.startIndex || line[line.index(before: opening.lowerBound)].isWhitespace,
              let first = line[opening.upperBound...].first, !first.isWhitespace,
              !line[opening.upperBound...].contains("*"), !line.contains("`"), !line.contains("\\"),
              !line.ranges(of: "**").count.isMultiple(of: 2),
              source.range(of: "```", options: .literal) == nil,
              source.range(of: "~~~", options: .literal) == nil,
              let end = line.lastIndex(where: { !$0.isWhitespace }) else { return source }
        let split = source.index(after: end)
        return source[..<split] + "**" + source[split...]
    }
}
