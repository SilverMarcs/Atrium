import Foundation

/// Turns Codex thread turns (app-server `ThreadItem`s) into transcript messages.
/// Only anonymous work boundaries and a live activity category reach chat.
nonisolated enum CodexTranscript {
    static func displayTurn(_ turn: [String: Any]) -> [String: Any] {
        turn.filter { ["id", "status", "items", "startedAt", "completedAt", "durationMs"].contains($0.key) }
    }

    /// Each turn's messages are its own, so turns can be turned into messages apart.
    static func messages(fromTurns turns: some Sequence<[String: Any]>) -> [TranscriptMessage] {
        var messages: [TranscriptMessage] = []
        var pendingQuestions: [AgentQuestion] = []
        for turn in turns {
            guard let turnID = turn["id"] as? String else { continue }
            // An answer item can finish before its turn does, or the turn can
            // fail after it, so only a completed turn has a final answer.
            let isCompleted = turn["status"] as? String == "completed"
            let first = messages.count
            var activeTool: ToolActivity?
            var segment = 0
            var isStarted = false
            var blocks: [TranscriptBlock] = []
            func flushAssistant() {
                guard !blocks.isEmpty else { return }
                messages.append(TranscriptMessage(id: "\(turnID).\(segment)", role: .assistant, blocks: blocks, activeToolKind: activeTool))
                activeTool = nil
                blocks = []
                segment += 1
            }
            for item in turn["items"] as? [[String: Any]] ?? [] {
                guard let id = item["id"] as? String else { continue }
                if item["type"] as? String == "userMessage" {
                    flushAssistant()
                    // Later prompts in a turn were steered into it.
                    let isSteer = isStarted
                    let editTarget = isSteer ? nil : turnID
                    isStarted = true
                    let text = (item["content"] as? [[String: Any]] ?? [])
                        .compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                        .joined(separator: "\n")
                    let questionAnswers = CodexQuestionReply.answers(in: text, to: pendingQuestions)
                    let displayText = questionAnswers?.map { $0.question + "\n" + $0.answer }.joined(separator: "\n\n") ?? text
                    pendingQuestions.removeAll()
                    let count = (item["content"] as? [[String: Any]] ?? []).filter {
                        $0["type"] as? String == "image" || $0["type"] as? String == "localImage"
                    }.count
                    if !displayText.isEmpty || count > 0 {
                        messages.append(TranscriptMessage(id: id, role: .user, blocks: displayText.isEmpty ? [] : [.text(displayText, id: id)], imageCount: count > 0 ? count : nil, questionAnswers: questionAnswers, editTarget: editTarget, isSteer: isSteer))
                    }
                } else if let report = report(in: item) {
                    // A subagent reporting back is input to the agent, not part of its reply.
                    // Codex opens a turn of its own for one that comes after the turn ended.
                    flushAssistant()
                    messages.append(TranscriptMessage(id: id, role: .user, blocks: [], isSteer: isStarted, relay: report))
                    isStarted = true
                } else if item["type"] as? String == "agentMessage" {
                    if let question = CodexAsyncQuestion(item: item) { pendingQuestions += question.questions }
                    if let text = item["text"] as? String, !text.isEmpty {
                        let phase = (item["phase"] as? String).flatMap(TranscriptBlock.Phase.init(rawValue:))
                            .map { $0 == .finalAnswer && !isCompleted ? .partialAnswer : $0 }
                        blocks.append(.text(text, id: id, phase: phase))
                    }
                } else if let image = generatedImage(in: item) {
                    blocks.append(.text(image, id: id))
                } else if item["type"] as? String == "mcpToolCall",
                          let page = ChatPages.page(forTool: "\(item["server"] as? String ?? "")/\(item["tool"] as? String ?? "")", arguments: item["arguments"], id: id) {
                    blocks.append(page)
                } else if item["type"] as? String == "contextCompaction" {
                    blocks.append(.event(.compacted, id: id))
                } else if toolTypes.contains(item["type"] as? String ?? "") {
                    blocks.append(.tools(count: 1, id: id))
                    if turn["status"] as? String == "inProgress", item["running"] as? Bool == true {
                        activeTool = item["activityKind"] as? ToolActivity ?? ToolActivity(tool: item["type"] as? String)
                    } else {
                        activeTool = nil
                    }
                }
            }
            if turn["status"] as? String == "interrupted" { blocks.append(.event(.stopped, id: "\(turnID).stopped")) }
            flushAssistant()
            guard messages.count > first, let seconds = (turn["startedAt"] as? NSNumber)?.doubleValue else { continue }
            let start = Date(timeIntervalSince1970: seconds)
            messages[first].turnStartedAt = start
            if isCompleted {
                if let ms = (turn["durationMs"] as? NSNumber)?.doubleValue {
                    messages[messages.count - 1].turnEndedAt = start.addingTimeInterval(ms / 1000)
                } else if let end = (turn["completedAt"] as? NSNumber)?.doubleValue {
                    messages[messages.count - 1].turnEndedAt = Date(timeIntervalSince1970: end)
                }
            }
        }
        return messages
    }

    /// Project a provider item before retaining it. Only user image
    /// positions survive. The original is fetched by turn and item ID.
    static func displayItem(_ item: [String: Any]) -> [String: Any]? {
        guard let type = item["type"] as? String, let id = item["id"] as? String else { return nil }
        var result: [String: Any] = ["type": type, "id": id]
        if item["status"] as? String == "inProgress" { result["running"] = true }
        if type == "commandExecution", let actions = item["commandActions"] as? [[String: Any]] {
            // Retain only the classification. Actions can duplicate entire scripts.
            switch actions.last?["type"] as? String {
            case "read", "listFiles": result["activityKind"] = ToolActivity.read
            case "search": result["activityKind"] = ToolActivity.search
            default: break
            }
        }
        switch type {
        case "userMessage":
            result["content"] = (item["content"] as? [[String: Any]] ?? []).map { part in
                part.filter { ["type", "text", "path", "imageRef"].contains($0.key) }
            }
        case "agentMessage":
            for key in ["text", "phase", "delivery", "questions"] { result[key] = item[key] }
        case "subAgentActivity":
            for key in ["agentThreadId", "agentPath", "kind"] { result[key] = item[key] }
        case "imageGeneration":
            result["status"] = item["status"]
            result["savedPath"] = item["savedPath"]
        case "contextCompaction": break
        default:
            guard toolTypes.contains(type) else { return nil }
            if type == "mcpToolCall", item["tool"] as? String == ChatPages.toolName {
                for key in ["server", "tool", "arguments"] { result[key] = item[key] }
            }
        }
        return result
    }

    /// The bytes of a `data:image/…;base64,` URL, as prompts carry pasted images.
    static func imageData(fromDataURL url: String) -> Data? {
        guard url.hasPrefix("data:image/"), let comma = url.firstIndex(of: ",") else { return nil }
        return Data(base64Encoded: String(url[url.index(after: comma)...]))
    }

    /// A subagent's report reaching its session. The host names it as it lists
    /// the subagent's thread, and by the path Codex gave it until then.
    private static func report(in item: [String: Any]) -> TranscriptRelay? {
        guard item["type"] as? String == "subAgentActivity", item["kind"] as? String == "completed" else { return nil }
        let path = (item["agentPath"] as? String)?.split(separator: "/").last.map(String.init)
        let name = [AgentProvider.codex.name, path].compactMap(\.self).joined(separator: " · ")
        return TranscriptRelay(kind: .results, senders: [.init(name: name, sessionID: item["agentThreadId"] as? String)])
    }

    /// A finished generated image, as Markdown pointing to the file Codex saved it to.
    private static func generatedImage(in item: [String: Any]) -> String? {
        guard item["type"] as? String == "imageGeneration", item["status"] as? String == "completed",
              let path = item["savedPath"] as? String, !path.isEmpty else { return nil }
        return MediaSource.markdownImage(path: path)
    }

    private static let toolTypes: Set = ["commandExecution", "fileChange", "mcpToolCall", "dynamicToolCall", "webSearch",
                                         "plan", "collabAgentToolCall", "subAgentActivity", "imageGeneration", "imageView"]
}
