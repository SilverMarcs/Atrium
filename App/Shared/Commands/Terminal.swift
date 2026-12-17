import Foundation

extension CommandKey {
    /// What the key sends, as a terminal in the program's current mode would.
    func text(applicationCursorKeys: Bool) -> String {
        let arrow = applicationCursorKeys ? "\u{1B}O" : "\u{1B}["
        return switch self {
        case .interrupt: "\u{03}"
        case .endOfInput: "\u{04}"
        case .escape: "\u{1B}"
        case .tab: "\t"
        case .enter: "\r"
        case .up: arrow + "A"
        case .down: arrow + "B"
        case .right: arrow + "C"
        case .left: arrow + "D"
        }
    }
}

nonisolated enum TerminalAction: String, Encodable, Sendable {
    case run, resume, detach, input, clear, close
}

nonisolated struct TerminalUpdate: Decodable {
    let workspaceID: UUID
    let commandID: UUID
    let runID: UUID
    let pid: Int?
    let history: String?
    let applicationCursorKeys: Bool?
    let bell: Bool?
    let cleared: Bool?
    let error: String?
    let exitCode: Int32?
}
