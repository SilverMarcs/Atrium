import Foundation

/// Times are milliseconds from turn/start or UserPromptSubmit. Only the
/// assistant's text events are stored, in arrival order, including ties.
struct ReplyCapture: Decodable {
    struct Delta: Decodable {
        let ms: Int
        let text: String
    }
    let provider: String
    let model: String
    let completedMS: Int
    let deltas: [Delta]

    static func load(_ name: String) throws -> Self {
        let url = URL(fileURLWithPath: "scripts/fixtures/reply-streams/\(name).json")
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }

    /// Model TranscriptFeed's cooldown. Treat simultaneous deltas as a batch,
    /// assume a ready reader at first text and zero load and transport time.
    func snapshots(cooldown: Int = 300) -> [Delta] {
        var text = ""
        var next = 0
        var result: [Delta] = []
        var remaining = deltas[...]
        while let first = remaining.first {
            let ms = max(next, first.ms)
            while let delta = remaining.first, delta.ms <= ms {
                text += remaining.removeFirst().text
            }
            result.append(Delta(ms: ms, text: text))
            next = ms + cooldown
        }
        return result
    }
}
