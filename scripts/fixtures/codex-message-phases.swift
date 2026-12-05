import Foundation

// Isolate the transcript and presentation code from unrelated app services.
// These fixtures never attach images or ask another provider to decode arguments.
nonisolated enum TranscriptImage {
    static func thumbnail(at url: URL) -> Data? { preconditionFailure("Unexpected image attachment") }
    static func thumbnail(_ data: Data) -> Data? { preconditionFailure("Unexpected image attachment") }
}
nonisolated enum AntigravityHistory {
    static func decodeArg(_ value: Any?) -> String? { value as? String }
}
nonisolated enum HostStorage {
    static var directory: URL { FileManager.default.temporaryDirectory.appending(path: "atrium-message-phases") }
}
nonisolated enum ToolServer { static let name = "atrium" }

@main
struct MessagePhaseTests {
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        precondition(condition(), message)
    }

    static func item(_ id: String, _ text: String, _ phase: String? = nil) -> [String: Any] {
        var item: [String: Any] = ["type": "agentMessage", "id": id, "text": text]
        if let phase { item["phase"] = phase }
        return item
    }

    static func turn(_ items: [[String: Any]], status: String = "completed") -> [String: Any] {
        ["id": "turn", "status": status, "items": items]
    }

    static func reply(_ message: TranscriptMessage, streaming: Bool = false) -> AssistantReply {
        AssistantReply(blocks: message.blocks, isStreaming: streaming, hasTurnAnswer: message.hasTurnAnswer)
    }

    @MainActor
    static func main() throws {
        let prompt: [String: Any] = ["id": "prompt", "type": "userMessage", "content": [["type": "text", "text": "Check fixture"]]]
        let work: [String: Any] = ["id": "tool", "type": "commandExecution", "command": "check fixture"]
        let items = [prompt, item("note", "Checking stderr.", "commentary"), work,
                     item("partial", "The path is valid.", "partial_answer"),
                     item("note2", "Checking the fixture.", "commentary"),
                     item("final", "The fixture is missing.", "final_answer")]
        let messages = CodexTranscript.messages(fromTurns: [turn(items)])
        let message = messages.last!
        check(message.blocks.compactMap(\.phase) == [.commentary, .partialAnswer, .commentary, .finalAnswer], "Parser must retain all phases")
        let live = reply(message, streaming: true)
        check(live.text == "Checking stderr.\n\nThe path is valid.\n\nChecking the fixture.\n\nThe fixture is missing.", "Live transcript must show all text, even after a final item arrives")
        check(live.steps.reduce(0) { $0 + $1.toolCount } == 1, "Live tool count must remain correct")
        let finished = reply(message)
        check(finished.text == "The path is valid.\n\nThe fixture is missing.", "Partial answers must remain alongside final answers")
        check(finished.steps.map(\.id) == ["note", "tool", "note2"], "Folded commentary must retain its position among tools")
        check(finished.steps.compactMap(\.text) == ["Checking stderr.", "Checking the fixture."], "Unfolding must recover the exact progress text")
        check(reply(message, streaming: true).text == live.text, "Resuming must unfold progress again")

        for status in ["inProgress", "interrupted", "failed"] {
            let unfinished = CodexTranscript.messages(fromTurns: [turn(items, status: status)]).last!
            check(reply(unfinished).text == live.text, "A final item alone must not fold an unfinished or failed turn")
        }
        let noFinal = CodexTranscript.messages(fromTurns: [turn(Array(items.dropLast()))]).last!
        check(reply(noFinal).text?.contains("Checking stderr.") == true, "Keep progress visible when there is no final answer")
        let emptyFinal = CodexTranscript.messages(fromTurns: [turn([item("note", "Progress", "commentary"), item("empty", "", "final_answer")])]).last!
        check(reply(emptyFinal).text == "Progress", "An empty final item must not hide all text")

        let steered = CodexTranscript.messages(fromTurns: [turn([
            prompt, item("before-steer", "First progress", "commentary"),
            ["id": "steer", "type": "userMessage", "content": [["type": "text", "text": "Also check docs"]]],
            item("after-steer", "Checking docs", "commentary"), item("done", "Done", "final_answer")
        ])])
        let segments = steered.filter { $0.role == .assistant }
        check(segments.count == 2, "A steer must retain the existing message boundaries")
        check(reply(segments[0]).text == nil && reply(segments[0]).steps.first?.text == "First progress", "Progress before a steer must also fold")
        check(reply(segments[1]).text == "Done", "Answer after a steer must stay visible")

        let legacy = CodexTranscript.messages(fromTurns: [turn([prompt, item("old", "Old progress"), item("old-answer", "Old answer")])]).last!
        check(reply(legacy).text == "Old progress\n\nOld answer", "Unclassified history must stay readable")
        let future = CodexTranscript.messages(fromTurns: [turn([item("future", "Future content", "new_phase"), item("answer", "Done", "final_answer")])]).last!
        check(reply(future).text == "Future content\n\nDone", "Unknown provider phases must stay visible")

        let image = CodexTranscript.messages(fromTurns: [turn([
            item("note", "Making image", "commentary"),
            ["id": "image", "type": "imageGeneration", "status": "completed", "savedPath": "/tmp/figure.png"],
            item("answer", "Here it is", "final_answer")
        ])]).last!
        check(reply(image).text?.contains("figure.png") == true, "Generated images must not disappear with progress")

        let pageBlocks = ChatPages.blocks(inReply: "Checking\n```atrium-page title=\"Chart\"\n<p>Chart</p>\n```", id: "page-note", phase: .commentary)
        check(pageBlocks.first?.page?.title == "Chart" && pageBlocks.last?.phase == .commentary, "Page extraction must preserve the remaining text's phase")
        let pageReply = AssistantReply(blocks: pageBlocks + [.text("Done", id: "done", phase: .finalAnswer)])
        check(pageReply.pages.count == 1 && pageReply.text == "Done", "Pages stay visible when their surrounding progress folds")

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let restored = try decoder.decode([TranscriptMessage].self, from: encoder.encode(messages))
        check(restored == messages && reply(restored.last!).text == finished.text, "Persistence and wire round trips must retain phases and completion")
        let oldJSON = Data(#"{"id":"old","role":"assistant","blocks":[{"text":{"text":"Legacy answer","id":"legacy"}}],"isSteer":false,"isWake":false}"#.utf8)
        let oldMessage = try decoder.decode(TranscriptMessage.self, from: oldJSON)
        check(oldMessage.hasTurnAnswer == nil && reply(oldMessage).text == "Legacy answer", "Old saved transcripts must still decode")
        // Older clients must ignore the new fields while retaining every note.
        let legacyBlock = try decoder.decode(LegacyBlock.self, from: encoder.encode(message.blocks[0]))
        check(legacyBlock == .text("Checking stderr.", id: "note"), "New text blocks must remain decodable by older clients")

        let conversation = CodexLiveConversation(turns: [turn([prompt], status: "inProgress")])
        conversation.apply("item/agentMessage/delta", params: ["turnId": "turn", "itemId": "stream", "delta": "Checking"])
        check(conversation.messages.last?.blocks.last?.phase == nil, "A delta without a started item has unknown phase")
        conversation.apply("item/completed", params: ["turnId": "turn", "item": item("stream", "Checking", "commentary")])
        conversation.apply("item/completed", params: ["turnId": "turn", "item": item("answer", "Done", "final_answer")])
        let beforeCompletion = conversation.messages
        check(reply(beforeCompletion.last!).text == "Checking\n\nDone", "Do not fold at item/completed")
        conversation.apply("turn/completed", params: ["turn": ["id": "turn", "status": "completed", "items": []]])
        let afterCompletion = conversation.messages
        check(reply(afterCompletion.last!).text == "Done", "Fold once turn/completed arrives")
        let delta = try decoder.decode(WireTranscriptDelta.self, from: encoder.encode(WireTranscriptDelta(from: beforeCompletion, to: afterCompletion)))
        var client = beforeCompletion
        client.apply(delta)
        check(client == afterCompletion, "Completion changes must reach clients even with no new text")
        conversation.restore([turn([prompt, item("stream", "Older progress", "commentary")])])
        check(reply(conversation.messages.last!).text == "Done", "Restoring history must not erase live phases or completion")

        for status in [AgentThreadStatus.processing, .waiting] {
            let turns = ConversationTurns(messages: messages, pendingPrompts: [], status: status)
            check(turns.liveIDs.contains(message.id), "Progress must remain unfolded while working or awaiting input")
        }
        let foldedReports = [
            TranscriptMessage(id: "report", role: .user, blocks: [], isSteer: true, relay: TranscriptRelay(kind: .results, senders: [.init(name: "Reviewer")])),
            segments[0]
        ].foldingReports()
        check(foldedReports.last?.hasTurnAnswer == true, "Folding agent reports must retain completion for pre-steer commentary")
        let wake = TranscriptMessage(id: "wake", role: .assistant, blocks: [.text("Resuming", id: "wake-note", phase: .commentary)], hasTurnAnswer: false, isWake: true)
        let resumed = ConversationTurns(messages: messages + [wake], pendingPrompts: [], status: .processing)
        check(resumed.messages.last?.hasTurnAnswer == false && resumed.liveIDs.contains(message.id), "A wake must replace the previous turn's completion and keep the joined reply live")
        check(reply(resumed.messages.last!, streaming: true).text?.hasSuffix("Resuming") == true, "Wake commentary must unfold with the rest of the live reply")

        print("Codex message phase regressions passed")
    }
}

// The text payload used before phase metadata was added.
private enum LegacyBlock: Codable, Equatable {
    case text(String, id: String)
    private enum TextCodingKeys: String, CodingKey {
        case _0 = "text"
        case id
    }
}
