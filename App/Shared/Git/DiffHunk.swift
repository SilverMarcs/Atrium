import Foundation

nonisolated struct DiffHunk: Identifiable {
    let id = UUID()
    var header: String           // e.g. "@@ -445,15 +439,15 @@ ResourceName"
    var lines: [DiffHunkLine]
    /// The raw patch text for this hunk (header + diff lines), used for git apply
    var patchText: String
}

/// The ranges in a `@@ -a,b +c,d @@` hunk header. Nil when either range lacks
/// its sign or its start; a missing or unreadable count reads as 1.
nonisolated struct DiffHunkHeader {
    let oldStart: Int
    let oldCount: Int
    let newStart: Int
    let newCount: Int

    init?(_ line: String) {
        guard line.hasPrefix("@@ -") else { return nil }
        let components = line.split(separator: " ").filter { $0 != "@@" }
        guard components.count >= 2,
              let (oldStart, oldCount) = Self.parseRange(components[0], expectedPrefix: "-"),
              let (newStart, newCount) = Self.parseRange(components[1], expectedPrefix: "+")
        else { return nil }
        self.oldStart = oldStart
        self.oldCount = oldCount
        self.newStart = newStart
        self.newCount = newCount
    }

    private static func parseRange(_ component: Substring, expectedPrefix: Character) -> (Int, Int)? {
        guard component.first == expectedPrefix else { return nil }
        let numbers = component.dropFirst().split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
        guard let start = numbers.first.flatMap({ Int(String($0)) }) else { return nil }
        let count = numbers.count > 1 ? (Int(String(numbers[1])) ?? 1) : 1
        return (start, count)
    }
}
