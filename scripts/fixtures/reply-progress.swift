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

    /// A reply of a turn with no other replies, as the timeline shows it.
    static func reply(_ message: TranscriptMessage, streaming: Bool = false) -> AssistantReply {
        let turns = ConversationTurns(messages: [message], pendingPrompts: [], status: streaming ? .processing : .idle)
        return AssistantReply(blocks: message.blocks, outline: turns.outline(of: message), isLive: streaming)
    }

    /// Each reply's visible text, as the timeline shows a conversation.
    static func texts(_ messages: [TranscriptMessage], status: AgentThreadStatus = .idle) -> [String?] {
        let turns = ConversationTurns(messages: messages, pendingPrompts: [], status: status)
        return turns.messages.filter { $0.role == .assistant }
            .map { AssistantReply(blocks: $0.blocks, outline: turns.outline(of: $0), isLive: turns.liveIDs.contains($0.id)).text }
    }

    /// The sections of the latest reply.
    static func sections(_ messages: [TranscriptMessage], status: AgentThreadStatus = .idle) -> [AssistantReply.Section] {
        let turns = ConversationTurns(messages: messages, pendingPrompts: [], status: status)
        let reply = turns.messages.last!
        return AssistantReply(blocks: reply.blocks, outline: turns.outline(of: reply), isLive: turns.liveIDs.contains(reply.id))
            .sections
    }

    /// What the pill above each section of the latest reply names. Nil where there's none.
    static func pills(_ messages: [TranscriptMessage], status: AgentThreadStatus = .idle) -> [String?] {
        sections(messages, status: status).map { $0.opening.first.map { $0.event?.rawValue ?? $0.reporter?.title ?? "" } }
    }

    static func userPrompt(_ id: String, isSteer: Bool = false) -> TranscriptMessage {
        TranscriptMessage(id: id, role: .user, blocks: [.text("Do it", id: id)], isSteer: isSteer)
    }

    static func agent(_ id: String, _ blocks: [TranscriptBlock], isWake: Bool = false) -> TranscriptMessage {
        TranscriptMessage(id: id, role: .assistant, blocks: blocks, isWake: isWake)
    }

    static func tools(_ id: String) -> TranscriptBlock { .tools(count: 1, latest: nil, id: id) }

    static func toolRows() throws {
        func agentEvent(_ name: String, _ kind: String) -> [String: Any] {
            ["id": name + kind, "type": "subAgentActivity", "kind": kind, "agentPath": "/root/" + name, "agentThreadId": name]
        }
        func command(_ id: String) -> [String: Any] {
            ["id": id, "type": "commandExecution", "command": "/bin/zsh -lc \"git status\""]
        }
        let items = [
            agentEvent("architecture", "started"), agentEvent("code_review", "started"),
            command("one"), command("two"), item("note", "Verifying.", "commentary"),
            command("three"), agentEvent("architecture", "completed"), command("four"), command("five"),
            agentEvent("code_review", "completed"), command("six"), command("seven"), item("answer", "Done.", "final_answer")
        ]
        let messages = CodexTranscript.messages(fromTurns: [turn([["id": "prompt", "type": "userMessage"]] + items)]).foldingReports()
        let message = try JSONDecoder().decode(TranscriptMessage.self, from: JSONEncoder().encode(messages.last!))
        let steps = reply(message).steps
        check(steps.map { $0.text ?? $0.title } == ["Architecture", "Code Review", "Ran 2 commands", "Verifying.", "Ran 5 commands"],
              "Matching reports must leave one named row per agent and preserve command groups")
        check(steps.last?.id == "three" && steps.last?.symbolName == "terminal", "Grouped commands keep their first ID and a terminal icon")
        check(reply(message, streaming: true).sections.flatMap(\.content).compactMap(\.reporter).count == 2, "Live reports remain visible")
        let live = agent("running", [message.blocks.dropLast().last!])
        let turns = ConversationTurns(messages: [live], pendingPrompts: [], status: .processing)
        let activity = TranscriptToolCall.activity(for: turns.latestToolCall, status: .processing)
        check(activity?.title == "Running" && activity?.command == "git status", "The spinner shows the unwrapped command")
        let waiting = ConversationTurns(messages: [live], pendingPrompts: [], status: .waiting)
        let pending = TranscriptToolCall.activity(for: waiting.latestToolCall, status: .waiting)
        check(waiting.outline(of: live).endsInFooter && pending?.title == "Needs input" && pending?.command == nil,
              "A command awaiting approval is neither running nor finished")
        let legacy = try JSONDecoder().decode(TranscriptToolCall.self, from: Data(#"{"name":"commandExecution","argument":"pwd"}"#.utf8))
        check(legacy.summary(count: 4) == "4 tool calls" && legacy.commandLine == "pwd",
              "A legacy host provides only the last kind in a mixed run")
        let bash = TranscriptToolCall(name: "Bash", arguments: ["command": "bash -c 'make test\nsecond line'"])
        check(bash?.commandLine == "make test", "Multiline wrappers must not expose the script body")
        let setup = TranscriptToolCall(name: "commandExecution", argument: "/bin/zsh -lc 'export D=/tmp/build; export DIR=\"$D\"; U=test-1; git diff --stat'")
        check(setup.commandLine == "git diff --stat",
              "The live command should start after shell setup")
        let script = TranscriptToolCall(name: "commandExecution", argument: #"/bin/zsh -lc 'python3 - <<'"'PY'"#)
        check(script.commandLine == "python3 - <<'PY'", "Keep quoted arguments when a multiline command is clipped")
        let quoted = TranscriptToolCall(name: "Bash", argument: "echo 'D=/tmp/build; git status'")
        check(quoted.commandLine == quoted.argument, "Keep assignments inside arguments intact")
        let image = TranscriptToolCall(name: "imageView", arguments: ["path": "/tmp/preview.png"])
        check(image?.summary(count: 1) == "Viewed preview.png" && image?.summary(count: 2) == "Viewed 2 images",
              "Image tools have readable single and grouped titles")
        var mixed: [TranscriptBlock] = []
        for (index, name) in ["Bash", "Read", "Edit", "run_command", "run_command"].enumerated() {
            let argument = name == "Read" || name == "Edit" ? "/src/App.swift" : "pwd"
            mixed.appendToolCall(.init(name: name, argument: argument), id: String(index))
        }
        check(reply(agent("mixed", mixed)).steps.map(\.title) == ["Ran pwd", "Read App.swift", "Edited App.swift", "Ran 2 commands"],
              "Different kinds stay distinct in the transcript and in Steps")
        let fork = agent("fork", mixed + [.text("Checking.", id: "note"), tools("last")])
        let handoff = ForkHandoff.text(of: [fork], from: .codex, fittingIn: 1_000)
        check(handoff?.contains("[5 tool calls]\n\nChecking.\n\n[1 tool call]") == true,
              "Forks count consecutive tools once across group boundaries")
    }

    @MainActor
    static func main() throws {
        try toolRows()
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
        check(live.sections.flatMap(\.content).reduce(0) { $0 + $1.toolCount } == 1, "Live tool count must remain correct")
        check(live.sections.flatMap(\.content).map(\.id) == ["note", "tool", "partial"], "Live tools stay between notes")
        let trailing = reply(agent("a", Array(message.blocks.prefix(2))), streaming: true)
        check(trailing.sections.flatMap(\.content).map(\.id) == ["note"], "The footer shows the running tool only once")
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
        check(texts(steered) == [nil, "Done"], "Progress before a steer folds, and the answer after it stays")

        let legacy = CodexTranscript.messages(fromTurns: [turn([prompt, item("old", "Old progress"), item("old-answer", "Old answer")])]).last!
        check(reply(legacy).text == "Old progress\n\nOld answer", "Unclassified history without tool calls must stay readable")
        let legacyWork = CodexTranscript.messages(fromTurns: [turn([prompt, item("old", "Old progress"), work, item("old-answer", "Old answer")])])
        check(texts(legacyWork) == ["Old answer"], "Unclassified Codex history folds as other providers do")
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
        let pageReply = reply(TranscriptMessage(id: "page", role: .assistant, blocks: pageBlocks + [.text("Done", id: "done", phase: .finalAnswer)]))
        check(pageReply.sections.flatMap { $0.content.compactMap(\.page) }.count == 1 && pageReply.text == "Done", "Pages stay visible when their surrounding progress folds")

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let restored = try decoder.decode([TranscriptMessage].self, from: encoder.encode(messages))
        check(restored == messages && reply(restored.last!).text == finished.text, "Persistence and wire round trips must retain phases and completion")
        let oldJSON = Data(#"{"id":"old","role":"assistant","blocks":[{"text":{"text":"Legacy answer","id":"legacy"}}],"isSteer":false,"isWake":false}"#.utf8)
        let oldMessage = try decoder.decode(TranscriptMessage.self, from: oldJSON)
        check(reply(oldMessage).text == "Legacy answer", "Old saved transcripts must still decode")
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
        let wake = TranscriptMessage(id: "wake", role: .assistant, blocks: [.text("Resuming", id: "wake-note", phase: .commentary)], isWake: true)
        let resumed = ConversationTurns(messages: messages + [wake], pendingPrompts: [], status: .processing)
        check(resumed.liveIDs.contains(message.id), "A wake must keep the joined reply live")
        check(texts(messages + [wake], status: .processing) == [finished.text! + "\n\nResuming"],
              "A wake leaves the turn before it folded and shows its own progress")

        // Providers that don't label their notes: Claude and Antigravity.
        let note = TranscriptBlock.text("Checking the build.", id: "note")
        let answer = TranscriptBlock.text("Build passes.", id: "answer")
        let plain = [userPrompt("p"), agent("a", [note, tools("t"), answer])]
        check(texts(plain) == ["Build passes."], "A finished turn keeps its notes in the steps")
        check(texts(plain, status: .processing) == ["Checking the build.\n\nBuild passes."], "A running turn shows every note")
        check(texts(plain, status: .waiting) == ["Checking the build.\n\nBuild passes."], "A turn waiting for input shows every note")
        check(texts([userPrompt("p"), agent("a", [note, tools("t")])]) == ["Checking the build."], "A turn stopped before an answer shows every note")
        check(texts([userPrompt("p"), agent("a", [note, tools("t"), .report(.init(name: "Reviewer"), id: "r")])]) == ["Checking the build."],
              "A turn ending on a report has no answer")

        let report = TranscriptBlock.text("Fixed the crash.\n\n- **Cause:** a nil window\n- **Fix:** guard it", id: "report")
        let long = TranscriptBlock.text(String(repeating: "A finding worth keeping. ", count: 17), id: "long")
        let media = TranscriptBlock.text("![shot](/tmp/shot.png)", id: "image")
        check(texts([userPrompt("p"), agent("a", [report, long, media, tools("t"), answer])])
                == [[report, long, media, answer].compactMap(\.text).joined(separator: "\n\n")],
              "Reports, long notes and media written before a final check stay in view")
        check(texts([userPrompt("p"), agent("a", [.text("1. First step", id: "n"), tools("t"), answer])]).first??.hasPrefix("1.") == true,
              "A numbered list reads as an answer")

        let steeredPlain = [userPrompt("p"), agent("a", [note, tools("t")]), userPrompt("s", isSteer: true),
                            agent("b", [.text("Also checking docs.", id: "n2"), tools("t2"), answer])]
        check(texts(steeredPlain) == [nil, "Build passes."], "A steered turn folds notes on both sides of the steer")

        let wakeBlocks: [TranscriptBlock] = [.report(.init(name: "Reviewer"), id: "wake-report"), .text("Applying the review.", id: "w1"), tools("t3")]
        let waking = sections(plain + [agent("w", wakeBlocks, isWake: true)], status: .processing)
        check(waking.flatMap(\.content).map(\.id) == ["answer", "w1", "t3"],
              "A wake keeps earlier tools folded and shows its report only in the pill")
        check(texts(plain + [agent("w", wakeBlocks, isWake: true)], status: .processing) == ["Build passes.\n\nApplying the review."],
              "A running wake leaves the turn before it folded")
        check(texts(plain + [agent("w", wakeBlocks + [.text("Applied.", id: "w2")], isWake: true)]) == ["Applied."],
              "A finished wake folds its own notes and the answer before it")

        // Subagents reporting back one by one, each waking the agent to a
        // status line or a report, then the final answer.
        func woke(_ id: String, _ blocks: TranscriptBlock...) -> TranscriptMessage {
            agent(id, [.report(.init(name: "Android"), id: "\(id)-report")] + blocks, isWake: true)
        }
        let woken = plain + [woke("w1", .text("Android is at 7 of 19.", id: "w1-text")), woke("w2", report, long),
                             woke("w3", .text("Android is at 8 of 19.", id: "w3-text")), woke("w4", .text("All done.", id: "w4-text"))]
        check(texts(woken) == ["All done."], "Only the last wake's answer stays, however long the answers before it")
        check(texts(woken, status: .processing) == ["Android is at 8 of 19.\n\nAll done."],
              "While a wake runs, the answer of the turn before it stays")
        check(texts(plain + [woke("w1", report, tools("t4"), .text("Checked.", id: "w1-text"))]) == [report.text! + "\n\nChecked."],
              "The last turn keeps a report written before its final check")
        check(texts(woken + [woke("w5", .text("Cleaning up.", id: "w5-text"), tools("t5"))]) == ["All done."],
              "A later wake that says nothing after its work leaves the answer before it, and its notes fold")
        check(texts([userPrompt("p"), agent("a", [note, tools("t"), media, answer]), woke("w1", .text("Build finished.", id: "w1-text"))])
                == [media.text! + "\n\nBuild finished."],
              "An earlier turn's image stays when a wake answers")
        check(texts([userPrompt("p"), agent("a", [.text("Looking.", id: "c1", phase: .commentary), tools("ct"), .text("First.", id: "c2", phase: .finalAnswer)]),
                     agent("w", [.text("Rechecking.", id: "c3", phase: .commentary), tools("cw"), .text("Second.", id: "c4", phase: .finalAnswer)], isWake: true)])
                == ["Second."],
              "Codex wakes keep only the latest final answer")
        check(texts(plain + [woke("w1", long), userPrompt("s", isSteer: true), agent("b", [tools("t6"), .text("Fixed.", id: "b-text")])])
                == ["Build passes.\n\n" + long.text!, "Fixed."],
              "A wake answering after a steer keeps its notes judged on their own")

        // Updates on a watched pull request, as Diffs' own relayed prompt brings them.
        func updated(_ id: String, with results: [RelayedMessage.Item] = [], _ blocks: TranscriptBlock...) -> [TranscriptMessage] {
            let notice = RelayedMessage.results(results + [.init(sessionID: nil, agent: TranscriptRelay.Sender.gitHub, text: "Checks passed.", outcome: nil, event: "#7 checks passed")])
            let relayed = TranscriptMessage(id: id, role: .user, blocks: [.text(notice, id: id)], relay: RelayedMessage.relay(in: notice)?.relay)
            return [relayed, agent("\(id)-reply", blocks)].foldingReports()
        }
        let opened = [userPrompt("p"), agent("a", [note, tools("t"), long])]
        let checked = updated("u1", .text("Reading the checks.", id: "u1-note"), tools("u1-tools"), .text("Checks pass.", id: "u1-text"))
        check(checked.count == 1 && checked[0].isWake, "A pull request update wakes the agent")
        check(texts(opened + checked) == [long.text! + "\n\nChecks pass."],
              "The answer before a pull request update stays beside the answer to it")
        check(texts(opened + checked, status: .processing) == [long.text! + "\n\nReading the checks.\n\nChecks pass."],
              "A running pull request update leaves the answer before it")
        check(texts(opened + checked + updated("u2", .text("Merged.", id: "u2-text"))) == [long.text! + "\n\nChecks pass.\n\nMerged."],
              "Each pull request update keeps its answer")
        check(texts(opened + updated("u3", .text("Cleaning up.", id: "u3-text"), tools("u3-tools"))) == [long.text!],
              "A pull request update that ends without an answer folds its notes")
        let result = RelayedMessage.Item(sessionID: "s", agent: "Codex · Docs", text: "Done.", outcome: .idle)
        check(texts(opened + updated("u4", with: [result], .text("Docs and checks are done.", id: "u4-text"))) == [long.text! + "\n\nDocs and checks are done."],
              "A pull request update arriving with another agent's result keeps the answer before it")
        check(texts(opened + [woke("w1", .text("Review is in.", id: "w1-text"))] + checked + [woke("w2", .text("Docs are done.", id: "w2-text"))])
                == ["Review is in.\n\nDocs are done."],
              "Other wakes still replace the answer before them, on both sides of an update")

        // What woke the agent separates its answers.
        check(pills(opened + checked) == [nil, "#7 checks passed"], "A pull request update sits between the answers around it")
        check(pills(opened + checked + updated("u2", .text("Merged.", id: "u2-text"))) == [nil, "#7 checks passed", "#7 checks passed"],
              "Each pull request update sits above its answer")
        check(pills(plain + [woke("w1", .text("All done.", id: "w1-text"))]) == [nil], "A wake whose answer is the only one left splits nothing")
        check(pills(plain + [agent("w", [.report(.init(name: "Reviewer"), id: "r1")], isWake: true)], status: .processing) == [nil, "Reviewer reported back"],
              "A wake shows before the agent writes anything")
        check(pills(opened + updated("u3", .text("Cleaning up.", id: "u3-text"), tools("u3-tools"))) == [nil], "A finished wake without an answer shows nothing")
        check(pills([userPrompt("p"), agent("a", [note, .report(.init(name: "Reviewer"), id: "r"), answer])], status: .processing) == [nil],
              "A report during a turn splits nothing")
        let reported = agent("a", [note, .report(.init(name: "Reviewer"), id: "r"), answer])
        check(reply(reported, streaming: true).sections.flatMap(\.content).map(\.id) == ["note", "r", "answer"],
              "Live reports stay between the notes around them")
        let chart = TranscriptBlock.page(pageBlocks[0].page!, id: "chart")
        check(reply(agent("a", [long, chart, answer])).sections.flatMap(\.content).map(\.id) == [long.id, chart.id, answer.id],
              "A page stays between the texts around it")
        let paged = [userPrompt("p"), agent("a", [chart, answer]), woke("w1", .text("All done.", id: "w1-text"))]
        check(sections(paged).map { $0.content.compactMap(\.page).count } == [1, 0] && sections(paged).map { $0.content.first?.text } == [nil, "All done."],
              "A page stays with its turn when the turn's answer folds")
        check(sections(woken).map(\.id) == sections(woken, status: .processing).suffix(1).map(\.id),
              "A section keeps its identity when the answer before it folds")

        // A compaction separates the texts around it, and a stop closes the turn it ended.
        let compacted = TranscriptBlock.event(.compacted, id: "c"), stopped = TranscriptBlock.event(.stopped, id: "s")
        check(pills([userPrompt("p"), agent("a", [long, tools("t"), compacted, tools("t2"), answer])]) == [nil, "compacted"],
              "A compaction sits between the texts around it")
        let folded = [userPrompt("p"), agent("a", [note, tools("t"), compacted, tools("t2"), .event(.compacted, id: "c2"), tools("t3"), answer])]
        check(pills(folded) == ["compacted"] && texts(folded) == [answer.text], "Compactions with nothing shown between them show once")
        check(sections(folded).map(\.id) == sections(folded, status: .processing).suffix(1).map(\.id),
              "A section keeps its identity when the notes before a compaction fold")
        check(pills([userPrompt("p"), agent("c", [compacted])]) == ["compacted"] && pills([agent("a", [answer, compacted])]) == [nil, "compacted"],
              "A compaction with nothing after it shows")
        check(pills(opened + updated("u5", compacted, .text("Checks pass.", id: "u5-text"))) == [nil, "#7 checks passed"],
              "A compaction before a wake's answer leaves what woke the agent in view")
        check(texts([userPrompt("p"), agent("a", [note, tools("t"), answer, compacted])]) == [answer.text], "A compaction isn't work after the answer")
        let cut = sections([userPrompt("p"), agent("a", [note, tools("t"), stopped])])
        check(cut.map { $0.content.first?.text } == [note.text] && cut[0].stop == stopped, "A stopped turn keeps its notes and shows where it stopped")
        check(sections([userPrompt("p"), agent("a", [stopped])]).map(\.stop) == [stopped], "A turn stopped before it said anything shows that")

        func codexTurn(_ status: String, _ items: [[String: Any]]) -> [String: Any] { ["id": "turn", "status": status, "items": items] }
        let asked: [String: Any] = ["id": "q", "type": "userMessage", "content": [["type": "text", "text": "Do it"]]]
        let said: [String: Any] = ["id": "m", "type": "agentMessage", "text": "Looking."]
        check(CodexTranscript.messages(fromTurns: [codexTurn("interrupted", [asked, said])]).last?.blocks.last?.event == .stopped, "An interrupted Codex turn ends stopped")
        check(CodexTranscript.messages(fromTurns: [codexTurn("completed", [asked, said])]).last?.blocks.compactMap(\.event) == [], "A completed Codex turn doesn't")
        let compacting = CodexLiveConversation(turns: [codexTurn("inProgress", [asked, said])])
        let compaction: [String: Any] = ["turnId": "turn", "item": ["id": "cc", "type": "contextCompaction"]]
        compacting.apply("item/started", params: compaction)
        check(compacting.messages.last?.blocks.compactMap(\.event) == [], "A Codex compaction doesn't show while it runs")
        compacting.apply("item/completed", params: compaction)
        check(compacting.messages.last?.blocks.compactMap(\.event) == [.compacted], "A Codex compaction shows once done")

        print("Reply progress regressions passed")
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
