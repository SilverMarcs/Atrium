import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

nonisolated enum HostStorage {
    static var directory: URL { URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent() }
    static var media: URL { directory.appending(path: "Media") }
}
nonisolated enum ToolServer { static let name = "diffs" }

/// A deterministic source for testing the real feed across separate visits.
@MainActor
final class AgentIntegrationStore {
    let threads = [AgentThread(sessionID: "test", provider: .codex, title: "", directory: "/tmp", updatedAt: .now, status: .done)]
    let settledThreadIDs: Set<String> = []
    var transcriptFeeds: [String: TranscriptFeed] = [:]
    let recentTranscripts = RecentTranscripts()
    var actionError: String?
    var reads = 0
    var latest = 100

    func thread(_ id: String) -> AgentThread? { threads.first }
    func openConversation(_ thread: AgentThread) async throws {}

    func historyPage(for thread: AgentThread, before: HistoryCursor? = nil,
                     preview: ((HistoryPage) -> Void)? = nil) async throws -> HistoryPage {
        reads += 1
        let end: Int
        if case .acp(let offset) = before { end = offset } else { end = latest }
        let rows = (end - 20..<end).map {
            TranscriptMessage(id: String($0), role: $0.isMultiple(of: 2) ? .user : .assistant, blocks: [.text("Test", id: "b")])
        }
        return HistoryPage(messages: rows, before: end == 20 ? nil : .acp(end - 20))
    }
}

@main @MainActor
enum ProviderHistoryTests {
    static func main() async throws {
        try await feed()
        try await oversizedItem()
        try await savedItems()
        try await unconfirmedSend()
        try await claude()
        try antigravity()
        try codex()
        try await media()
        try await dimensions()
        print("Provider history regressions passed")
    }

    static func feed() async throws {
        let store = AgentIntegrationStore()
        let id = store.threads[0].id
        let first = TranscriptFeed(taskID: id, integrations: store)
        await withCheckedContinuation { ready in first.start { _ in ready.resume() } }
        precondition(store.reads == 1 && first.hasOlder)
        try await first.loadEarlier()
        guard case .transcript(_, let expanded) = first.current else { fatalError() }
        precondition(expanded.count == 40 && store.reads == 2)
        first.stop()

        let next = TranscriptFeed(taskID: id, integrations: store)
        await withCheckedContinuation { ready in
            next.start { _ in ready.resume() }
            guard case .transcript(_, let cached) = next.current else { fatalError() }
            precondition(cached == Array(expanded.suffix(20)) && store.reads == 2)
            precondition(next.resume(TranscriptWindow(expanded, earlierCount: 1)))
        }
        guard case .transcript(_, let resumed) = next.current else { fatalError() }
        precondition(resumed == expanded && store.reads == 4)
        next.stop()

        store.latest += 2
        store.recentTranscripts.remove(id)
        let offline = TranscriptFeed(taskID: id, integrations: store)
        await withCheckedContinuation { ready in
            offline.start { _ in ready.resume() }
            precondition(offline.resume(TranscriptWindow(Array(expanded.suffix(20)), earlierCount: 1)))
        }
        guard case .transcript(_, let caughtUp) = offline.current else { fatalError() }
        precondition(caughtUp.contains(where: { $0.id == "80" }) && caughtUp.last?.id == "101")
        precondition(store.reads == 6)
        offline.stop()
    }

    static func oversizedItem() async throws {
        let path = CommandLine.arguments[1]
        let other = CodexHistoryReader(path: path)
        let big = CodexHistoryReader(path: path)
        defer { other.close(); big.close() }
        let initial = try await other.turns("small", cursor: nil, limit: 1)
        let page = try await big.turns("big", cursor: nil, limit: 10)
        let rows = try await big.hydrate(page, thread: "big", home: HostStorage.directory)
        let messages = CodexTranscript.messages(fromTurns: rows)
        let blocks = messages.flatMap(\.blocks).compactMap(\.text)
        precondition(blocks.count == 3 && blocks.first == "before" && blocks.last == "after")
        let next = try await other.turns("small", cursor: nil, limit: 1)
        precondition(initial.rows.first?["reads"] as? Int == 1)
        precondition(next.rows.first?["reads"] as? Int == 2)
    }

    static func unconfirmedSend() async throws {
        let store = AgentIntegrationStore()
        let thread = store.threads[0]
        let file = HostStorage.directory.appending(path: "queue.json")
        let queue = PromptQueue(integrations: store, file: file)
        let socket = CodexSocket()
        defer { socket.close() }
        let path = CommandLine.arguments[1]
        try await socket.connect(path: path)
        queue.deliver = { _, _ in
            let _: Data = try await withCheckedThrowingContinuation { continuation in
                let pending = CodexSocket.PendingRequest(method: "turn/start", reply: continuation)
                socket.onClose = { pending.interrupted($0) }
                socket.send(Data(#"{"method":"turn/start","params":{"threadId":"test"}}"#.utf8))
            }
        }
        // A paired tool has no local requester ID. Its permissions still
        // survive a relaunch and its prompt cannot merge with a user's.
        precondition(queue.add("Check", images: [], to: thread.id, as: UUID(), ceiling: .supervised))
        precondition(!queue.add("Other", images: [], to: thread.id, as: UUID()))
        precondition(!queue.add("Other", images: [], to: thread.id, as: UUID(), ceiling: .fullAccess))
        queue.observe(thread)
        for _ in 0..<100 where store.actionError == nil { try await Task.sleep(for: .milliseconds(50)) }
        precondition(store.actionError?.contains("did not confirm") == true)
        precondition(queue.queuedPrompt(for: thread.id)?.requiresReview == true)
        try await socket.connect(path: path)
        let restored = PromptQueue(integrations: store, file: file)
        restored.deliver = queue.deliver
        restored.observe(thread)
        try await Task.sleep(for: .milliseconds(1200))
        let entry = restored.take(from: thread.id)
        precondition(entry?.text == "Check" && entry?.ceiling == .supervised)
    }

    static func savedItems() async throws {
        let home = HostStorage.directory
        let reader = CodexHistoryReader(path: CommandLine.arguments[1])
        defer { reader.close() }
        let page = try await reader.turns("saved", cursor: nil, limit: 10)
        for _ in 0..<2 {
            let turns = try await reader.hydrate(page, thread: "saved", home: home)
            let rows = CodexTranscript.messages(fromTurns: turns)
            precondition(rows.first?.imageCount == 1 && rows.contains { $0.isSteer && $0.text == "Also" })
            precondition(rows.flatMap(\.blocks).compactMap(\.text) == ["Working", "Also", "Done"])
            let bytes = try JSONEncoder().encode(rows)
            precondition(bytes.count < 2048 && !String(decoding: bytes, as: UTF8.self).contains("omit-this"))
        }
        let turn = await CodexSavedItems.turn(home: home, thread: "saved", item: "steer")
        precondition(turn == "turn")
        for (thread, revision) in [("stale", "v1"), ("saved", "v2")] {
            let miss = await CodexSavedItems.read(home: home, thread: thread, turns: ["turn"], revision: revision)
            precondition(miss.isEmpty)
        }
    }

    static func claude() async throws {
        let transcript = ClaudeLiveTranscript(history: HistoryPage(messages: []))
        transcript.prompt("Review", id: "p")
        transcript.tool(["tool_name": "Read", "tool_use_id": "r", "tool_input": ["file_path": "private"]])
        precondition(transcript.messages.last?.lastToolKind == .read)
        transcript.tool(["tool_name": "Edit", "tool_use_id": "e"])
        precondition(transcript.messages.last?.lastToolKind == .edit)
        transcript.finish("Done")
        precondition(transcript.messages.last?.lastToolKind == nil)
        precondition(transcript.messages.first?.turnStartedAt != nil && transcript.messages.last?.turnEndedAt != nil)
        let saved = ClaudeTranscript.messages(fromLines: [
            #"{"type":"user","uuid":"u","timestamp":"2026-06-07T10:00:00.000Z","message":{"content":"Review"}}"#,
            #"{"type":"assistant","uuid":"a","message":{"content":[{"type":"text","text":"Done"}]}}"#,
            #"{"type":"system","uuid":"s","subtype":"stop_hook_summary","timestamp":"2026-06-07T10:00:12.000Z"}"#
        ].map { Data($0.utf8) })
        precondition(saved.last?.turnEndedAt?.timeIntervalSince(saved.first!.turnStartedAt!) == 12)
        let root = HostStorage.directory
        let project = root.appending(path: "projects/test")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let id = UUID().uuidString
        let file = project.appending(path: id + ".jsonl")
        let history = ClaudeSessionHistory(configDirectory: root)
        var log = Data()
        for i in 0..<27 {
            let parent: Any = i == 0 ? NSNull() as Any : "a\(i - 1)"
            let content: [[String: Any]] = [["type": "text", "text": "Prompt \(i)"],
                                             ["type": "image", "source": ["data": "YQ=="]]]
            let user: [String: Any] = ["type": "user", "uuid": "u\(i)", "parentUuid": parent, "message": ["content": content]]
            let reply: [String: Any] = ["type": "assistant", "uuid": "a\(i)", "parentUuid": "u\(i)",
                                        "message": ["content": [["type": "text", "text": "Reply \(i)"]]]]
            for row in [user, reply] {
                log.append(try JSONSerialization.data(withJSONObject: row))
                log.append(10)
            }
        }
        log.append(Data(#"{"type":"last-prompt","leafUuid":"a25"}"#.utf8))
        try log.write(to: file)
        var cursor: HistoryCursor?
        var ids: [String] = []
        repeat {
            let page = try await history.page(id, before: cursor)!.page
            let prompts = page.messages.filter { $0.role == .user }
            precondition((1...10).contains(prompts.count))
            precondition(prompts.allSatisfy { $0.images == nil && $0.imageCount == 1 })
            ids.insert(contentsOf: prompts.map(\.id), at: 0)
            cursor = page.before
        } while cursor != nil
        precondition(ids == (0..<26).map { "u\($0)" })
        let images = try await history.promptImages(id, messageID: "u3")
        precondition(images == [Data([97])])
        let missing = try await history.promptImages(id, messageID: "u3", only: 1)
        precondition(missing.isEmpty)

        // The chain before a compaction is followed from its logical parent,
        // even when a `last-prompt` record before it names a later leaf.
        let compacted = UUID().uuidString
        try [
            #"{"type":"user","uuid":"before","parentUuid":null,"message":{"content":"Before"}}"#,
            #"{"type":"assistant","uuid":"reply","parentUuid":"before","message":{"content":[{"type":"text","text":"Reply"}]}}"#,
            #"{"type":"last-prompt","leafUuid":"after"}"#,
            #"{"type":"system","subtype":"compact_boundary","uuid":"boundary","parentUuid":null,"logicalParentUuid":"reply"}"#,
            #"{"type":"user","uuid":"after","parentUuid":"boundary","message":{"content":"After"}}"#
        ].joined(separator: "\n").write(to: project.appending(path: compacted + ".jsonl"), atomically: true, encoding: .utf8)
        let resumed = try await history.page(compacted)!.page
        precondition(resumed.messages.filter { $0.role == .user }.map(\.id) == ["before", "after"])
    }

    static func antigravity() throws {
        var live = ACPConversation(sessionID: "live")
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        live.send("Review", images: [], isSteer: false, startedAt: start)
        for (id, name, kind, activity) in [("a", "search_web", "search", ToolActivity.web),
                                           ("b", "view_image", "read", .image), ("c", "unknown", "edit", .edit)] {
            precondition(live.apply(["sessionUpdate": "tool_call", "toolCallId": id, "name": name, "kind": kind]))
            let active = try live.page(before: nil, excluding: 0)
            precondition(active.messages.last?.lastToolKind == activity)
        }
        live.finish()
        let settled = try live.page(before: nil, excluding: 0)
        precondition(settled.messages.first?.turnStartedAt == start && settled.messages.last?.turnEndedAt != nil)
        precondition(settled.messages.last?.lastToolKind == nil)
        precondition(live.apply(["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "Awake"]]))
        let resumed = try live.page(before: nil, excluding: 0)
        precondition(resumed.messages.first?.turnStartedAt == nil && resumed.messages.last?.turnEndedAt == nil)

        var conversation = ACPConversation(sessionID: "session")
        for n in 1...213 {
            conversation.send("Prompt \(n)", images: [], isSteer: false)
            let updated = conversation.apply(["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "Reply"]])
            precondition(updated)
        }
        let first = HostStorage.directory.appending(path: "available.jpg")
        let missing = HostStorage.directory.appending(path: "expired.jpg")
        try Data([1]).write(to: first)
        let requested = try ACPConversation.readImages([first, missing], only: 0)
        precondition(requested == [Data([1])])
        do {
            _ = try ACPConversation.readImages([first, missing], only: nil)
            fatalError("Returned incomplete originals for an edit")
        } catch is CocoaError {}
        conversation.restoreMediaCounts([2])
        var end: Int?
        var rows: [TranscriptMessage] = []
        repeat {
            let page = try conversation.page(before: end, excluding: 0)
            precondition(page.messages.count <= 40)
            rows.insert(contentsOf: page.messages, at: 0)
            if case .acp(let next) = page.before { end = next } else { end = nil }
        } while end != nil
        precondition(Set(rows.map(\.id)).count == 426 && rows.first?.imageCount == 2)
        precondition(rows.filter { $0.role == .user }.map(\.text) == (1...213).map { "Prompt \($0)" })
    }

    static func codex() throws {
        let huge = String(repeating: "x", count: 17 * 1024 * 1024)
        let command: [String: Any] = ["type": "commandExecution", "id": "tool", "command": "ls\n" + huge, "aggregatedOutput": huge]
        let prompt: [String: Any] = ["type": "userMessage", "id": "p", "content": [["type": "image", "url": huge]]]
        let items = [prompt, command].compactMap(CodexTranscript.displayItem)
        precondition(items[1]["aggregatedOutput"] == nil && items[1]["command"] == nil)
        let chat = CodexLiveConversation(turns: [])
        chat.apply("turn/started", params: ["turn": ["id": "new", "status": "inProgress"]])
        chat.restore([["id": "old", "status": "completed", "items": items]])
        precondition(chat.messages.first?.imageCount == 1 && chat.activeTurnID == "new")
        let bytes = try JSONEncoder().encode(chat.messages)
        precondition(bytes.count < 1024)
    }

    static func dimensions() async throws {
        let folder = HostStorage.directory
        let thread = AgentThread(sessionID: "media", provider: .claude, title: "", directory: folder.path, updatedAt: .now, status: .done)
        let url = folder.appending(path: "some image.jpg")
        func save(width: Int, rotated: Bool) {
            let context = CGContext(data: nil, width: width, height: 24, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            let sink = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(sink, context.makeImage()!, [kCGImagePropertyOrientation: rotated ? 6 : 1] as CFDictionary)
            precondition(CGImageDestinationFinalize(sink))
        }
        save(width: 48, rotated: true)
        let movie = folder.appending(path: "upright.mov")
        let writer = try AVAssetWriter(outputURL: movie, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.jpeg, AVVideoWidthKey: 64, AVVideoHeightKey: 32
        ])
        input.transform = CGAffineTransform(rotationAngle: .pi / 2)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        precondition(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        var buffer: CVPixelBuffer?
        precondition(CVPixelBufferCreate(nil, 64, 32, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess)
        precondition(adaptor.append(buffer!, withPresentationTime: .zero))
        input.markAsFinished()
        await writer.finishWriting()
        precondition(writer.status == .completed)
        let media = TranscriptMedia()
        let clip = TranscriptMessage(id: "video", role: .assistant, blocks: [.text("![video](upright.mov)", id: "v")])
        let video = await media.prepare([clip], of: thread)[0]
        precondition(video.mediaSizes == ["upright.mov": CGSize(width: 32, height: 64)])
        let text = #"""
        ![local](<some image.jpg> "Keep this caption")
        ![duplicate](some%20image.jpg)
        ![web](https://example.org/photo.jpg)
        ![missing](missing.png)
        ![sized](<clip.mov> "1920x1080")
        """#
        let row = TranscriptMessage(id: "row", role: .assistant, blocks: [.text(text, id: "text", phase: .commentary)])
        let result = await media.prepare([row], of: thread)[0]
        precondition(result.blocks == row.blocks && result.mediaSizes == ["some image.jpg": CGSize(width: 24, height: 48)])
        let existing = MediaSource.markdownImages(in: text).last!
        precondition(existing.source == "clip.mov" && existing.size == CGSize(width: 1920, height: 1080))
        let joined = [TranscriptMessage(id: "start", role: .assistant, blocks: []), result].foldingReports()
        precondition(joined.count == 1 && joined[0].mediaSizes == result.mediaSizes)
        for binary in [true, false] {
            let data = try HostCodec.encode(result, binary: binary)
            let copy = try HostCodec.decode(TranscriptMessage.self, from: data, binary: binary)
            precondition(copy == result)
        }
        save(width: 72, rotated: false)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 1)], ofItemAtPath: url.path)
        let updated = await media.prepare([row], of: thread)[0]
        precondition(updated.mediaSizes == ["some image.jpg": CGSize(width: 72, height: 24)])
        try FileManager.default.removeItem(at: url)
        let deleted = await media.prepare([row], of: thread)[0]
        precondition(deleted.mediaSizes == nil)
    }

    static func media() async throws {
        let thread = AgentThread(sessionID: "a", provider: .codex, title: "", directory: "/tmp", updatedAt: .now, status: .done)
        let markup = """
        | Recording | Notes |
        | --- | --- |
        | ![clip](/tmp/clip.mp4) | ![Notes](<layout notes.pdf> "pdf:4:820000") |
        """
        let row = TranscriptMessage(id: "r", role: .assistant, blocks: [.text(markup, id: "t")])
        _ = await TranscriptMedia().prepare([row], of: thread)
        let recent = RecentTranscripts()
        recent.put(HistoryPage(messages: [row]), for: thread)
        precondition(recent.get(thread)?.messages == [row])
        var changed = thread
        changed.updatedAt.addTimeInterval(1)
        precondition(recent.get(changed) == nil)
        recent.put(HistoryPage(messages: Array(repeating: row, count: 513)), for: thread)
        precondition(recent.get(thread) == nil)
        let restored = TranscriptMedia()
        restored.restore(thread)
        precondition(restored.shows(image: "/tmp/clip.mp4", in: thread.id))
        precondition(restored.shows(image: "/tmp/layout notes.pdf", in: thread.id))
        precondition(!restored.shows(image: "/tmp/layout notes.pdf", in: "other"))
        precondition(!restored.shows(image: "/tmp/clip.mp4", in: "other"))
        restored.forget(thread.id)
        restored.restore(thread)
        precondition(!restored.shows(image: "/tmp/clip.mp4", in: thread.id))
    }
}
