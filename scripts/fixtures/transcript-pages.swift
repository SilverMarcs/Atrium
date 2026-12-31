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

    static func checkPageBudgets() throws {
        var history = (0..<80).map(message)
        // Video URLs don't count as the bytes of the videos or impose a media cap.
        for index in history.indices where history[index].role == .assistant {
            history[index].blocks = [.text("![Clip](/tmp/clip-\(index).mp4)", id: "video")]
        }
        precondition(TranscriptWindow.page(in: history) == Array(history.suffix(60)))
        history.append(message(80))
        let odd = TranscriptWindow.page(in: history)
        precondition(odd.count == 59 && odd.first?.id == "22")

        // Prompt previews consume the same budget as other encoded content.
        history.removeLast()
        for index in history.indices where history[index].role == .user {
            history[index].images = [Data(repeating: UInt8(index), count: 150 * 1024)]
        }
        let page = TranscriptWindow.page(in: history)
        precondition(page == Array(history.suffix(6)))
        let bytes = try HostCodec.encode(page, binary: true).count
        precondition(bytes <= 512 * 1024)
        let older = TranscriptWindow.page(in: history, resuming: .init(page, earlierCount: 74), earlier: true)
        precondition(older == Array(history.suffix(12)))

        // Even a single giant reply cannot push out either of the last two
        // pairs, including when a new prompt is still waiting for its reply.
        history[79].blocks = [.text(String(repeating: "x", count: 600 * 1024), id: "large")]
        precondition(TranscriptWindow.page(in: history) == Array(history.suffix(4)))
        history.append(message(80))
        precondition(TranscriptWindow.page(in: history) == Array(history.suffix(5)))
        history[80].isSteer = true
        history.append(message(81))
        var wake = message(83)
        wake.isWake = true
        history.append(wake)
        precondition(TranscriptWindow.page(in: history) == Array(history.suffix(7)))

        var longTurn = (0..<70).map(message)
        for index in 4..<70 where longTurn[index].role == .user { longTurn[index].isSteer = true }
        precondition(TranscriptWindow.page(in: longTurn) == longTurn)
        precondition(TranscriptWindow.page(in: []).isEmpty)

        // A reconnect keeps the whole visit. A reopen can patch only the
        // suffix the client actually retained, even with different budgets.
        let pages = TranscriptPages()
        let stream = TranscriptStream(taskID: "media", subscription: pages.subscribe())
        var visible: [TranscriptMessage] = []
        let latest = stream.update(history)!
        precondition(pages.apply(latest, to: &visible))
        let earlier = stream.update(history, earlier: true)!
        precondition(pages.apply(earlier, to: &visible) && visible.count > 7)
        stream.close(disconnected: true)
        visible = pages.close(visible)
        precondition(visible.count == 7)
        let encoded = try HostCodec.encode(pages.subscribe(), binary: true)
        let request = try HostCodec.decode(TranscriptSubscription.self, from: encoded, binary: true)
        precondition(request.cachedRevision == nil && request.cachedPage?.count == 7)
        let reopened = TranscriptStream(taskID: "media", subscription: request)
        let unchanged = reopened.update(history)!
        guard case .current = unchanged.change else { fatalError("Trimmed cache retransmitted") }
        precondition(pages.apply(unchanged, to: &visible))
        // Older clients do not say how much of the closed chat they retained.
        let legacy = TranscriptStream(taskID: "media", subscription: .init(cachedRevision: earlier.revision))
        guard case .snapshot = legacy.update(history)?.change else { fatalError("Unknown cache patched") }
    }

    static func checkUpstreamPaging() {
        let a = TranscriptPages()
        let b = TranscriptPages()
        let first = TranscriptStream(taskID: "chat", subscription: a.subscribe())
        let other = TranscriptStream(taskID: "chat", subscription: b.subscribe())
        var view: [TranscriptMessage] = []
        var second: [TranscriptMessage] = []
        let tail = (40..<60).map(message)
        let all = (0..<60).map(message)
        precondition(a.apply(first.update(tail, hasOlder: true)!, to: &view))
        precondition(b.apply(other.update(tail, hasOlder: true)!, to: &second))
        precondition(a.hasEarlier && first.needsHistory(in: tail))
        precondition(a.apply(first.update(all, earlier: true)!, to: &view))
        precondition(!a.hasEarlier && view == all)
        precondition(!other.needsHistory(in: all) && second == tail)
        first.close(disconnected: true)
        let reopened = TranscriptStream(taskID: "chat", subscription: a.subscribe())
        precondition(a.apply(reopened.update(all)!, to: &view) && view == all)
        let next = all + [message(60)]
        precondition(a.apply(reopened.update(next)!, to: &view) && view == next)
        precondition(b.apply(other.update(next)!, to: &second) && second == tail + [message(60)])
        precondition(b.apply(other.update(next, earlier: true)!, to: &second) && second == next)
    }

    static func checkHelloUpdates() {
        var received: [HostDictationState?] = []
        let client = ServerConnection(isLocal: false, send: { event in
            if case .hello(let hello) = event { received.append(hello.dictation) }
        })
        var hello = HostHello(hostID: "mac", hostName: "Mac", protocolVersion: HostProtocol.version,
                              homeDirectory: "/", dictation: .downloading)
        client.sendHello(hello)
        hello.dictation = .ready
        client.authenticated(as: ClientDevice(id: UUID(), name: "iPhone"), hello: hello)
        precondition(received == [.downloading, .ready])
        client.sendHello(hello)
        precondition(received == [.downloading, .ready])
    }

    static func main() throws {
        checkHelloUpdates()
        checkUpstreamPaging()
        checkScrollPolicy()
        try checkPageBudgets()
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
            precondition(pages.refreshing && !pages.canLoadEarlier)
            if let stale = updates.last {
                precondition(pages.apply(stale, to: &visible) && pages.refreshing)
            }
            publish()
            precondition(!pages.refreshing)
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

        history[2109].blocks += [.tools(count: 1, id: "tool"), .text("e", id: "next")]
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
        _ = legacy.subscribe()
        precondition(legacy.hasEarlier && !legacy.canLoadEarlier)
        precondition(legacy.legacyPage(history).count == 60 && legacy.canLoadEarlier)
        precondition(legacy.legacyPage(history, earlier: true).count == 120)
        precondition(legacy.legacyPage(history + [message(2104)]).count == 121)
        precondition(legacy.legacyPage([]).isEmpty && !legacy.hasEarlier)
        _ = pages.subscribe()
        _ = pages.close(visible)
        precondition(!pages.refreshing && !pages.canLoadEarlier)
        print("Transcript pagination tests passed")
    }
}
