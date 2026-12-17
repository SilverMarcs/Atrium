import Foundation

/// The T3 terminal stream supplies a snapshot and a run identity for input.
/// A delayed keystroke must never reach a replacement process.
nonisolated struct TerminalRun: Codable, Sendable, Equatable {
    let runID: UUID
}

nonisolated struct WireCommandOutput: Codable, Sendable, Equatable {
    let id: UUID
    let lines: [String]
    let live: TerminalRun?
    let usesApplicationCursorKeys: Bool
}
