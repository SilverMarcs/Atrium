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
    static var directory: URL { FileManager.default.temporaryDirectory.appending(path: "diffs-message-phases") }
}
nonisolated enum ToolServer { static let name = "diffs" }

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
        let turns = ConversationTurns(provider: .codex, messages: [message], pendingPrompts: [], status: streaming ? .processing : .idle)
        return AssistantReply(blocks: message.blocks, outline: turns.outline(of: message), isLive: streaming)
    }

    /// Each reply's visible text, as the timeline shows a conversation.
    static func texts(_ messages: [TranscriptMessage], provider: AgentProvider = .claude, status: AgentThreadStatus = .idle) -> [String?] {
        let turns = ConversationTurns(provider: provider, messages: messages, pendingPrompts: [], status: status)
        return turns.messages.filter { $0.role == .assistant }
            .map { AssistantReply(blocks: $0.blocks, outline: turns.outline(of: $0), isLive: turns.liveIDs.contains($0.id)).text }
    }

    /// The sections of the latest reply.
    static func sections(_ messages: [TranscriptMessage], status: AgentThreadStatus = .idle) -> [AssistantReply.Section] {
        let turns = ConversationTurns(provider: .claude, messages: messages, pendingPrompts: [], status: status)
        let reply = turns.messages.last!
        return AssistantReply(blocks: reply.blocks, outline: turns.outline(of: reply), isLive: turns.liveIDs.contains(reply.id))
            .sections
    }

    /// What the divider above each section of the latest reply names. Nil where there's none.
    static func dividers(_ messages: [TranscriptMessage], status: AgentThreadStatus = .idle) -> [String?] {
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
        check(steps.map(\.id) == ["architecturestarted", "code_reviewstarted", "one", "two", "note", "three", "four", "five", "six", "seven"],
              "Keep every call in order and fold matching reports into agent launches")
        check(steps[0].symbolName == Subagents.systemImage && steps.activityCounts.first?.symbol == Subagents.systemImage,
              "Agent steps and counts use the navigation symbol")
        let collaboration = ["spawnAgent", "wait", "sendInput", "resumeAgent", "closeAgent", "newAction"].map {
            ["id": $0, "type": "collabAgentToolCall", "tool": $0]
        }
        let calls = CodexTranscript.messages(fromTurns: [turn(collaboration)]).flatMap(\.blocks)
        check(calls.count == collaboration.count && calls.allSatisfy { $0.symbolName == Subagents.systemImage },
              "Collaboration tools share the subagent icon")
        check(calls.map(\.title) == ["Subagent", "Wait for agents", "Send input to agent", "Resume agent", "Close agent", "newAction"],
              "Collaboration actions keep distinct labels")
        let spawn: [String: Any] = ["id": "spawn", "type": "collabAgentToolCall", "tool": "spawnAgent",
                                    "arguments": ["name": "Reviewer"]]
        check(CodexTranscript.messages(fromTurns: [turn([spawn])]).first?.blocks.first?.title == "Reviewer",
              "A named agent keeps its launch label")
        let dynamic: [[String: Any]] = ["wait", "send_input"].map {
            ["id": $0, "type": "dynamicToolCall", "tool": $0, "arguments": ["name": "sample"]]
        }
        let generic = CodexTranscript.messages(fromTurns: [turn(dynamic)]).flatMap(\.blocks)
        check(generic.map(\.title) == ["Wait sample", "Send input sample"] && generic.allSatisfy { $0.symbolName == "hammer" },
              "Unrelated tools keep their arguments and generic icon")
        let rows = reply(message, streaming: true).sections.flatMap(\.rows)
        check(rows.map(\.id) == ["architecturestarted", "note", "three", "answer"],
              "Each live run has one stable chip between notes")
        check(rows[0].blocks.map(\.title) == ["Architecture", "Code Review", "git status", "git status"],
              "The mixed chip opens all agents and commands in order")
        check(rows[2].blocks.map(\.id) == ["three", "four", "five", "six", "seven"],
              "Matching reports no longer split the command run")
        let overview = AssistantReply.rows(in: steps)
        check(overview.map(\.id) == ["architecturestarted", "note", "three"] && overview[1].text == "Verifying.",
              "The Steps overview keeps each progress note between its activity links")
        check(overview.filter(\.isActivity).map(\.blocks) == [rows[0].blocks, rows[2].blocks],
              "Steps links open exactly the same ordered details as the corresponding live chips")
        let notes: [TranscriptBlock] = [.text("First.", id: "first"), .text("Second.", id: "second")]
        check(AssistantReply.rows(in: notes + [tools("one")]).map(\.id) == ["first", "second", "one"],
              "Adjacent notes stay individually visible before a single activity")
        let live = agent("running", Array(message.blocks.dropLast()))
        let history = reply(live, streaming: true).sections.flatMap(\.rows).last!
        check(history.id == rows[2].id && history.blocks == rows[2].blocks,
              "A note ends the run without changing the chip or adding the last call twice")
        let readNext = TranscriptBlock.tools(count: 1, latest: .init(name: "Read", argument: "/src/App.swift"), id: "next")
        let next = agent("running", live.blocks + [readNext])
        let updated = reply(next, streaming: true).sections.flatMap(\.rows).last!
        check(updated.id == history.id && updated.blocks == history.blocks + [readNext],
              "The active call joins the existing chip immediately")
        for status in [AgentThreadStatus.processing, .done] {
            let turns = ConversationTurns(provider: .codex, messages: [next], pendingPrompts: [], status: status)
            let selected = AssistantReply.activity(id: history.id, in: next.blocks, outline: turns.outline(of: next))
            check(selected?.blocks == updated.blocks, "An open Steps sheet keeps its group when the reply folds")
        }
        let newRun = agent("running", message.blocks + [readNext])
        let newChip = reply(newRun, streaming: true).sections.flatMap(\.rows).last!
        check(newChip.blocks == [readNext] && newChip.id == readNext.id, "The first call after a note starts its own chip")
        check(AssistantReply.activity(id: history.id, in: newRun.blocks, outline: ReplyOutline())?.blocks == history.blocks,
              "A later tool group doesn't replace the group being inspected")
        let folded = agent("folded", [readNext, .text("Checking.", id: "pause", phase: .commentary),
                                      tools("later"), .text("Done.", id: "done", phase: .finalAnswer)])
        let outline = ConversationTurns(provider: .codex, messages: [folded], pendingPrompts: [], status: .done).outline(of: folded)
        check(AssistantReply.activity(id: readNext.id, in: folded.blocks, outline: outline)?.blocks == [readNext],
              "A folded progress note still separates the inspected run from later calls")
        let reports = agent("reports", [
            message.blocks[0],
            .report(.init(name: "Reviewer", asksQuestion: true, sessionID: "architecture"), id: "question"),
            .report(.init(name: "Reviewer", sessionID: "architecture", event: "Finished"), id: "event"),
            .report(.init(name: "Reviewer", sessionID: "other"), id: "other"),
            .report(.init(name: "Reviewer", sessionID: "architecture"), id: "result")
        ])
        check(reply(reports, streaming: true).sections.flatMap(\.content).filter { $0.reporter != nil }.map(\.id)
              == ["question", "event", "other"], "Only a matching completion folds into its launch")
        let turns = ConversationTurns(provider: .codex, messages: [live], pendingPrompts: [], status: .processing)
        check(turns.outline(of: live).toolStatus == .processing && TranscriptToolCall.activity(for: turns.latestToolCall, status: .processing) == "git status",
              "The full activity label keeps the unwrapped arguments")
        let waiting = ConversationTurns(provider: .codex, messages: [live], pendingPrompts: [], status: .waiting)
        check(waiting.outline(of: live).toolStatus == .waiting && TranscriptToolCall.activity(for: waiting.latestToolCall, status: .waiting) == "Needs input",
              "A command awaiting approval is neither running nor finished")
        let commands = CodexTranscript.messages(fromTurns: [turn([
            ["id": "first", "type": "commandExecution", "command": "make"],
            ["id": "second", "type": "commandExecution", "command": "make"],
            ["id": "once", "type": "commandExecution", "command": "sleep 10"]
        ])])
        let finished = ConversationTurns(provider: .codex, messages: commands, pendingPrompts: [], status: .done)
        var shell = try JSONDecoder().decode(WireBackgroundSession.self, from: Data(#"{"id":"shell","provider":"codex","command":"make"}"#.utf8))
        check(finished.runningStepIDs(for: [shell]).isEmpty, "An old host cannot disambiguate repeated commands")
        shell.stepID = "second"
        let decoded = try JSONDecoder().decode(WireBackgroundSession.self, from: JSONEncoder().encode(shell))
        let running = finished.runningStepIDs(for: [decoded])
        check(commands[0].blocks.filter { running.contains($0.id) }.map(\.id) == ["second"], "Only the launching step spins")
        shell.stepID = nil
        shell.command = "sleep 10"
        check(finished.runningStepIDs(for: [shell]) == ["once"], "A unique command can identify a session without an ID")
        check(finished.runningStepIDs(for: []).isEmpty, "Stopped sessions leave no running steps")
        let legacy = try JSONDecoder().decode(TranscriptToolCall.self, from: Data(#"{"name":"commandExecution","argument":"pwd"}"#.utf8))
        check(legacy.summary(count: 4) == "4 tool calls" && legacy.summary(count: 1) == "pwd",
              "A legacy host provides only the last kind in a mixed run")
        let oldRun = agent("old", [.tools(count: 4, latest: legacy, id: "old")])
        let oldSteps = reply(oldRun, streaming: true).sections.flatMap(\.content)
        check(oldSteps.map(\.title) == ["4 tool calls"], "Include the active call once in older grouped runs")
        for count in [2, 3] {
            let current = TranscriptToolCall(name: "Bash", argument: "git status")
            let grouped = agent("grouped", [.tools(count: count, latest: current, id: "commands")])
            let run = reply(grouped, streaming: true).sections.flatMap(\.content)
            check(run == grouped.blocks && run.activityCounts.first?.count == count && run.first?.symbolName == "terminal",
                  "A grouped run keeps its tool type, count and latest command")
        }
        let bash = TranscriptToolCall(name: "Bash", arguments: ["command": "bash -c 'make test\nsecond line'"])
        check(bash?.summary(count: 1) == "make test", "Multiline wrappers must retain the first line with its arguments")
        let setup = TranscriptToolCall(name: "commandExecution", argument: "/bin/zsh -lc 'LANG=C /usr/bin/git diff --stat'")
        check(setup.summary(count: 1) == "LANG=C /usr/bin/git diff --stat", "Keep inline assignments, paths and options")
        check(TranscriptToolCall.activity(for: setup, status: .processing, compact: true) == "git",
              "Progress shows only the executable after shell wrappers and assignments")
        check(TranscriptToolCall.activity(for: setup, status: .waiting, compact: true) == "Needs input",
              "An approval replaces the compact command name")
        let path = TranscriptToolCall(name: "Bash", argument: #"  "/Applications/My Tools/bin/check" --verbose"#)
        check(TranscriptToolCall.activity(for: path, status: .processing, compact: true) == "check",
              "Quoted paths keep just the executable name")
        let script = TranscriptToolCall(name: "commandExecution", argument: #"/bin/zsh -lc 'python3 - <<'"'PY'"#)
        check(script.summary(count: 1) == "python3 - <<'PY'", "Preserve quoted arguments when a multiline command is clipped")
        let quoted = TranscriptToolCall(name: "Bash", argument: "echo 'D=/tmp/build; git status'")
        check(quoted.summary(count: 1) == quoted.argument, "Keep assignments inside arguments intact")
        for (line, name) in [("git diff --stat", "git"), ("LANG=C /usr/bin/git status", "/usr/bin/git"),
                             (#"export D="/tmp/my dir"; python3 -c 'print(1)'"#, "python3"),
                             (#""/Applications/My Tools/bin/check" --verbose"#, #""/Applications/My Tools/bin/check""#),
                             ("pwd; git status", "pwd")] {
            check(TranscriptToolCall.executableRange(in: line).map { String(line[$0]) } == name,
                  "Emphasize the executable and preserve the surrounding command text")
        }
        let read = TranscriptToolCall(name: "Read", argument: "/src/App.swift")
        check(TranscriptToolCall.activity(for: read, status: .processing) == "Reading /src/App.swift", "Live tools show their paths")
        check(TranscriptToolCall.activity(for: read, status: .processing, compact: true) == "Reading",
              "Compact activity omits tool arguments")
        let image = TranscriptToolCall(name: "imageView", arguments: ["path": "/tmp/preview.png"])
        check(image?.summary(count: 1) == "Viewed /tmp/preview.png" && image?.summary(count: 2) == "Viewed 2 images",
              "Image tools have readable single and grouped titles")
        var mixed: [TranscriptBlock] = []
        for (index, name) in ["Bash", "Read", "Edit", "run_command", "run_command"].enumerated() {
            let argument = name == "Read" || name == "Edit" ? "/src/App.swift" : "pwd"
            mixed.appendToolCall(.init(name: name, argument: argument), id: String(index))
        }
        check(reply(agent("mixed", mixed)).steps.map(\.title) == ["pwd", "Read /src/App.swift", "Edited /src/App.swift", "pwd", "pwd"],
              "Different kinds stay distinct in the transcript and in Steps")
        check(mixed.activitySummary == "Ran commands, read files and edited files", "Summarize each category once in icon order")
        check(overview[2].blocks.activitySummary == "Ran commands", "Summarize commands without exposing arguments")
        let web = TranscriptBlock.tools(count: 1, latest: .init(name: "WebSearch"), id: "web")
        let unknown = TranscriptBlock.tools(count: 4, latest: legacy, id: "old")
        let research = overview[2].blocks + [unknown, web]
        check(research.activitySummary == "Ran commands, used tools and searched the web" && [unknown].activitySummary == "Used tools",
              "Summaries respect legacy grouping and specific tool categories")
        let report = TranscriptBlock.report(.init(name: "Review"), id: "report")
        check((research + [report]).activitySummary == "Ran commands, used tools, searched the web and received reports",
              "Reports appear alongside the tools")
        let search = TranscriptBlock.tools(count: 1, latest: .init(name: "Grep"), id: "search")
        check([mixed[1], search].activitySummary == "Read and searched files", "File actions share their object")
        check([search, mixed[1]].activitySummary == "Searched files and read files", "Search-first runs keep icon order")
        let withReports = mixed + [report, unknown]
        let chips = reply(agent("mixed", withReports + [readNext]), streaming: true).sections.flatMap(\.rows)
        check(chips.count == 1 && chips.first?.blocks == withReports + [readNext], "Reports and older transcripts share the same chip")
        let counts = withReports.activityCounts
        check(counts.map(\.symbol) == ["terminal", "doc.text", "pencil", "arrowshape.turn.up.backward", "hammer"]
              && counts.map(\.count) == [3, 1, 1, 1, 4], "Count repeated kinds once, without guessing at legacy calls")
        let otherKinds: [TranscriptBlock] = ["Grep", "WebSearch", "imageView", "Task", "Custom"].enumerated().map {
            .tools(count: 1, latest: .init(name: $1), id: "other-\($0)")
        } + [.report(.init(name: "Job", event: "Finished"), id: "job")]
        let all = withReports + otherKinds
        check(reply(agent("all", all), streaming: true).sections.flatMap(\.rows).map(\.blocks) == [all],
              "Search, web, image, agent, custom tools and background events stay in the run")
        check(all.activityCounts.count == 10, "Every activity category contributes to the summary")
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
        check(trailing.sections.flatMap(\.content).map(\.id) == ["note", "tool"], "A first call immediately appears in the reply")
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
        check(texts(steered, provider: .codex) == [nil, "Done"], "Progress before a steer folds, and the answer after it stays")

        let legacy = CodexTranscript.messages(fromTurns: [turn([prompt, item("old", "Old progress"), item("old-answer", "Old answer")])]).last!
        check(reply(legacy).text == "Old progress\n\nOld answer", "Unclassified history without tool calls must stay readable")
        let legacyWork = CodexTranscript.messages(fromTurns: [turn([prompt, item("old", "Old progress"), work, item("old-answer", "Old answer")])])
        check(texts(legacyWork, provider: .codex) == ["Old progress\n\nOld answer"], "Unclassified Codex text stays visible across tools")
        let future = CodexTranscript.messages(fromTurns: [turn([item("future", "Future content", "new_phase"), item("answer", "Done", "final_answer")])]).last!
        check(reply(future).text == "Future content\n\nDone", "Unknown provider phases must stay visible")

        let image = CodexTranscript.messages(fromTurns: [turn([
            item("note", "Making image", "commentary"),
            ["id": "image", "type": "imageGeneration", "status": "completed", "savedPath": "/tmp/figure.png"],
            item("answer", "Here it is", "final_answer")
        ])]).last!
        check(reply(image).text?.contains("figure.png") == true, "Generated images must not disappear with progress")

        for name in ["mcp__diffs__show_page", "diffs/show_page", "mcp_diffs_show_page"] {
            let page = ChatPages.page(forTool: name, arguments: ["file": "/missing.html"], id: name)
            check(page != nil, "Expected a page for \(name)")
        }
        for prefix in ["diffs", "atrium"] {
            let task = RelayedMessage.task("Review", from: "Agent").replacing("diffs-", with: "\(prefix)-")
            check(RelayedMessage.relay(in: task)?.body == "Review", "Keep relayed requests readable")
            let fork = "<\(prefix)-handoff from=\"Agent\">\nHistory\n</\(prefix)-handoff>\n\nContinue"
            check(ForkHandoff.request(in: fork) == "Continue", "Keep fork history out of the prompt")
        }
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
            let turns = ConversationTurns(provider: .codex, messages: messages, pendingPrompts: [], status: status)
            check(turns.liveIDs.contains(message.id), "Progress must remain unfolded while working or awaiting input")
        }
        let wake = TranscriptMessage(id: "wake", role: .assistant, blocks: [.text("Resuming", id: "wake-note", phase: .commentary)], isWake: true)
        let resumed = ConversationTurns(provider: .codex, messages: messages + [wake], pendingPrompts: [], status: .processing)
        check(resumed.liveIDs.contains(message.id), "A wake must keep the joined reply live")
        check(texts(messages + [wake], provider: .codex, status: .processing) == [finished.text! + "\n\nResuming"],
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
        check(waking.flatMap(\.content).map(\.id) == ["answer", "wake-report", "w1", "t3"],
              "A wake keeps earlier tools folded and shows its report before the new text")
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
        let followUp = agent("w", [.text("Rechecking.", id: "c3", phase: .commentary), tools("cw"),
                                   .text("Summary.", id: "c4", phase: .finalAnswer)], isWake: true)
        for provider in [AgentProvider.codex, .claude] {
            check(texts(messages + [followUp], provider: provider) == [finished.text! + "\n\nSummary."],
                  "Codex answers survive wakes even when inherited by a fork")
        }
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
        check(dividers(opened + checked) == [nil, "#7 checks passed"], "A pull request update sits between the answers around it")
        check(dividers(opened + checked + updated("u2", .text("Merged.", id: "u2-text"))) == [nil, "#7 checks passed", "#7 checks passed"],
              "Each pull request update sits above its answer")
        check(dividers(plain + [woke("w1", .text("All done.", id: "w1-text"))]) == [nil], "A wake whose answer is the only one left splits nothing")
        let reports = [TranscriptBlock.report(.init(name: "Reviewer"), id: "r1"), .report(.init(name: "Tester"), id: "r2")]
        let reporting = plain + [agent("w", reports + [tools("next")], isWake: true)]
        let resumedTools = ConversationTurns(provider: .claude, messages: reporting, pendingPrompts: [], status: .processing)
        let resumedReply = resumedTools.messages.last!
        let resumedOutline = resumedTools.outline(of: resumedReply)
        check(AssistantReply.activity(id: "t", in: resumedReply.blocks, outline: resumedOutline)?.blocks == [tools("t")],
              "An open Steps sheet keeps the selected group when a background task wakes the agent")
        check(AssistantReply.activity(id: "r1", in: resumedReply.blocks, outline: resumedOutline)?.blocks == reports + [tools("next")],
              "Selecting the wake's group shows only its own reports and tools")
        let liveReports = sections(reporting, status: .processing)
        check(liveReports.flatMap(\.opening).isEmpty && liveReports.flatMap(\.rows).filter(\.isActivity).map(\.blocks) == [reports + [tools("next")]],
              "Reports that wake the agent share the next tool chip without a divider")
        let completed = ConversationTurns(provider: .codex, messages: messages + [agent("w", reports + followUp.blocks, isWake: true)],
                                          pendingPrompts: [], status: .idle)
        let joined = completed.messages.last!
        let completedReply = AssistantReply(blocks: joined.blocks, outline: completed.outline(of: joined), isLive: false)
        check(completedReply.sections.flatMap(\.opening).isEmpty && completedReply.steps.filter { $0.reporter != nil } == reports,
              "Completed reports appear once in Steps without a divider between Codex answers")
        let event = TranscriptBlock.report(.init(name: "Job", event: "Finished"), id: "job")
        let mixed = sections(plain + [agent("w", reports + [event, .text("Done.", id: "done")], isWake: true)], status: .processing)
        check(mixed.flatMap(\.opening) == [event] && mixed.flatMap(\.rows).filter(\.isActivity).map(\.blocks) == [reports],
              "Only the background event appears in a mixed wake divider")
        let toolOnlyWake = sections([userPrompt("p"), agent("a", [tools("t")]), woke("w1")], status: .processing)
        check(toolOnlyWake.flatMap(\.opening).isEmpty && toolOnlyWake.flatMap(\.content).map(\.id) == ["w1-report"],
              "A live report with no preceding visible answer stays in the first activity chip")
        check(dividers(opened + updated("u3", .text("Cleaning up.", id: "u3-text"), tools("u3-tools"))) == [nil], "A finished wake without an answer shows nothing")
        check(dividers([userPrompt("p"), agent("a", [note, .report(.init(name: "Reviewer"), id: "r"), answer])], status: .processing) == [nil],
              "A report during a turn splits nothing")
        let reported = agent("a", [note, .report(.init(name: "Reviewer"), id: "r"), answer])
        check(reply(reported, streaming: true).sections.flatMap(\.content).map(\.id) == ["note", "r", "answer"],
              "Live reports stay between the notes around them")
        let chart = TranscriptBlock.page(pageBlocks[0].page!, id: "chart")
        check(reply(agent("a", [long, chart, answer])).sections.flatMap(\.content).map(\.id) == [long.id, chart.id, answer.id],
              "A page stays between the texts around it")
        let aroundPage = agent("p", [tools("before"), chart, tools("after")])
        check(reply(aroundPage, streaming: true).sections.flatMap(\.rows).map(\.id) == ["before", "chart", "after"],
              "A page separates chips and keeps its own content")
        let paged = [userPrompt("p"), agent("a", [chart, answer]), woke("w1", .text("All done.", id: "w1-text"))]
        check(sections(paged).map { $0.content.compactMap(\.page).count } == [1, 0] && sections(paged).map { $0.content.first?.text } == [nil, "All done."],
              "A page stays with its turn when the turn's answer folds")
        check(sections(woken).map(\.id) == sections(woken, status: .processing).suffix(1).map(\.id),
              "A section keeps its identity when the answer before it folds")

        // A compaction separates the texts around it, and a stop closes the turn it ended.
        let compacted = TranscriptBlock.event(.compacted, id: "c"), stopped = TranscriptBlock.event(.stopped, id: "s")
        check(dividers([userPrompt("p"), agent("a", [long, tools("t"), compacted, tools("t2"), answer])]) == [nil, "compacted"],
              "A compaction sits between the texts around it")
        let folded = [userPrompt("p"), agent("a", [note, tools("t"), compacted, tools("t2"), .event(.compacted, id: "c2"), tools("t3"), answer])]
        check(dividers(folded) == ["compacted"] && texts(folded) == [answer.text], "Compactions with nothing shown between them show once")
        check(sections(folded).map(\.id) == sections(folded, status: .processing).suffix(1).map(\.id),
              "A section keeps its identity when the notes before a compaction fold")
        check(dividers([userPrompt("p"), agent("c", [compacted])]) == ["compacted"] && dividers([agent("a", [answer, compacted])]) == [nil, "compacted"],
              "A compaction with nothing after it shows")
        check(dividers(opened + updated("u5", compacted, .text("Checks pass.", id: "u5-text"))) == [nil, "#7 checks passed"],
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
