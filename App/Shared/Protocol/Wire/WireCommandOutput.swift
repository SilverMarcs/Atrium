import Foundation

/// Companions attach to an existing T3 session. The prefix contains earlier
/// one-off commands and the current prompt, which aren't part of this PTY.
nonisolated struct TerminalRun: Codable, Sendable, Equatable {
    let runID: UUID
    let pid: Int
    var prefix: [String]
}

nonisolated struct WireCommandOutput: Codable, Sendable, Equatable {
    static let maximumLines = 3000
    var id = UUID()
    var lines: [String] = []
    var live: TerminalRun?
    var usesApplicationCursorKeys = false

    mutating func clear() {
        self = WireCommandOutput()
    }

    mutating func appendLine(_ line: String) {
        replace(with: lines + [line])
    }

    mutating func receive(_ update: TerminalUpdate, prefix: inout [String]) {
        if update.cleared == true {
            clear()
            prefix = []
        }
        if let history = update.history {
            var rows = history.components(separatedBy: "\n")
            if rows.last == "" { rows.removeLast() }
            replace(with: prefix + rows)
        }
        if let mode = update.applicationCursorKeys { usesApplicationCursorKeys = mode }
        if let error = update.error { appendLine(error) }
    }

    private mutating func replace(with rows: [String]) {
        // Each run has a T3 tail limit. Also bound the combined one-off runs
        // when a console stays open for many commands with long lines.
        var size = 0
        var tail = rows.suffix(WireCommandOutput.maximumLines)
        for index in tail.indices.reversed() {
            size += tail[index].utf8.count
            if size > 1_048_576 {
                tail = tail[(index + 1)...]
                break
            }
        }
        let fixed = lines.dropLast()
        if tail.count < lines.count || !tail.starts(with: fixed) { id = UUID() }
        lines = Array(tail)
    }
}
