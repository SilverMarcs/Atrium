import Foundation

@main @MainActor
enum TranscriptPageTests {
    static func message(_ i: Int) -> TranscriptMessage {
        TranscriptMessage(id: String(i), role: i.isMultiple(of: 2) ? .user : .assistant,
                          blocks: [.text("Message \(i)", id: "b")])
    }

    static func checkScrollPolicy() {
        var policy = ConversationScrollPolicy()
        let first = TranscriptTracker(taskID: "chat", hasTranscript: true, count: 60, lastID: "120", visit: UUID())
        let earlier = TranscriptTracker(taskID: "chat", hasTranscript: true, count: 120, lastID: "120", visit: first.visit)
        let appended = TranscriptTracker(taskID: "chat", hasTranscript: true, count: 121, lastID: "121", visit: first.visit)
        precondition(policy.observe(from: first, to: first))
        precondition(!policy.observe(from: first, to: earlier) && !policy.animatesGrowth)
        precondition(!policy.observe(from: earlier, to: appended) && policy.animatesGrowth)

        // Reopening a retained iPhone detail resets to the end, even if
        // the newest page is unchanged. Joining an existing visit does not.
        var reopened = first
        reopened.visit = UUID()
        precondition(policy.observe(from: appended, to: reopened) && !policy.animatesGrowth)
        precondition(policy.observe(from: first, to: reopened))
        var cached = first
        cached.visit = nil
        precondition(!policy.observe(from: cached, to: reopened))
        let draft = TranscriptTracker(taskID: "draft", hasTranscript: true, count: 0, lastID: nil)
        precondition(!policy.observe(from: draft, to: first, preservingTurn: true))
    }

    static func main() throws {
        checkScrollPolicy()
        let pages = TranscriptPages()
        let topic = HostTopic.transcript(taskID: "chat")
        var history = (0..<2000).map(message)
        var visible: [TranscriptMessage] = []
        var updates: [TranscriptUpdate] = []
        let receive: (HostEvent) -> Void = { event in
            let data = try! HostCodec.encode(ServerFrame.event(event), binary: true)
            guard case .event(.transcriptUpdate("chat", let update)) =
                    try! HostCodec.decode(ServerFrame.self, from: data, binary: true) else { fatalError() }
            updates.append(update)
            precondition(pages.apply(update, to: &visible))
        }
        var connection = ServerConnection(isLocal: true, send: receive)
        func publish() {
            connection.deliver(.transcript(taskID: "chat", messages: history), for: topic)
            precondition(visible == Array(history.suffix(visible.count)))
        }
        func open() {
            connection.subscribe(topic, transcript: pages.subscribe())
            publish()
        }

        open()
        precondition(visible.count == 60 && pages.hasEarlier)
        let visit = pages.subscription!
        connection.sendEarlier(history, taskID: "chat", subscription: visit)
        guard case .replace(0, 0, let earlier) = updates.last?.change else { fatalError() }
        precondition(visible.count == 120 && earlier.count == 60)
        history += (2000..<2110).map(message)
        publish()
        precondition(visible.count == 230 && visible.first?.id == "1880")
        // A reconnect keeps all loaded messages. A delayed request for the
        // previous subscription cannot page the new one.
        connection.preserveTranscriptsForReconnect()
        connection = ServerConnection(isLocal: true, send: receive)
        open()
        guard case .current = updates.last?.change else { fatalError("Reconnected history retransmitted") }
        connection.sendEarlier(history, taskID: "chat", subscription: visit)
        precondition(visible.count == 230)
        let old = updates.last!
        connection.unsubscribe(topic)
        visible = pages.close(visible)
        open()
        guard case .current = updates.last?.change else { fatalError("Unchanged page retransmitted") }
        precondition(visible.count == 60)
        precondition(pages.apply(old, to: &visible) && visible.count == 60)

        var bytes = 0
        for _ in 0..<100 {
            let index = history.count - 1
            history[index].blocks = [.text(history[index].text + String(repeating: "a", count: 100), id: "b")]
            publish()
            guard case .extend(_, _, _, let text, _) = updates.last?.change else { fatalError() }
            precondition(text.utf8.count == 100)
            bytes += try HostCodec.encode(ServerFrame.event(.transcriptUpdate(taskID: "chat", update: updates.last!)), binary: true).count
        }
        precondition(bytes < 100_000)
        print("100 streaming updates: \(bytes) bytes")

        history[2109].blocks += [.tools(count: 1, latest: nil, id: "tool"), .text("e", id: "next")]
        publish()
        history[2109].blocks[2] = .text("e\u{301}🙂", id: "next")
        publish()
        history[2109].blocks[2] = .text("Rewritten", id: "next", phase: .finalAnswer)
        publish()
        history[2109].blocks.removeLast()
        publish()
        history.removeLast(10)
        publish()
        precondition(visible.count == 50)
        while pages.hasEarlier {
            let count = visible.count
            connection.sendEarlier(history, taskID: "chat", subscription: pages.subscription!)
            precondition(visible.count > count)
        }
        precondition(visible == history)
        history.append(message(2100))
        publish()
        precondition(visible == history)
        connection.unsubscribe(topic)
        visible = pages.close(visible)
        history.append(message(2101))
        open()
        precondition(visible.count == 60 && visible.last?.id == "2101")
        let stale = TranscriptUpdate(subscription: pages.subscription!, base: UUID(), earlierCount: 1, change: .current)
        precondition(!pages.apply(stale, to: &visible))
        open()
        precondition(visible.count == 60)

        // Saving a turn can change IDs while the connection is down.
        connection.sendEarlier(history, taskID: "chat", subscription: pages.subscription!)
        precondition(visible.count == 120)
        connection.preserveTranscriptsForReconnect()
        connection = ServerConnection(isLocal: true, send: receive)
        history[history.count - 120].id = "saved"
        history += [message(2102), message(2103)]
        open()
        precondition(visible.count == 122 && visible.first?.id == "saved")

        let legacy = TranscriptPages()
        precondition(legacy.legacyPage(history).count == 60)
        precondition(legacy.legacyPage(history, earlier: true).count == 120)
        precondition(legacy.legacyPage(history + [message(2104)]).count == 121)
        precondition(legacy.legacyPage([]).isEmpty && !legacy.hasEarlier)
        print("Transcript pagination tests passed")
    }
}
