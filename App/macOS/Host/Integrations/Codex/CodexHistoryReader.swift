import Foundation

/// One independent read transaction per history page. Only one RPC is
/// pending on this socket. Even a size failure before the response ID is
/// readable cannot tear down live conversations or their approvals.
@MainActor
final class CodexHistoryReader {
    typealias Row = [String: Any]

    // Keep live background terminal output for its dedicated viewer. These
    // notifications have no consumer in Diffs, even during a live turn.
    static let unusedNotifications = [
        "turn/diff/updated", "turn/plan/updated", "item/fileChange/outputDelta",
        "item/fileChange/patchUpdated", "item/mcpToolCall/progress", "item/plan/delta",
        "item/reasoning/summaryPartAdded", "item/reasoning/summaryTextDelta", "item/reasoning/textDelta"
    ]
    /// Cache only compact projected bytes, scoped to a provider revision.
    /// A new revision, branch or projection schema misses automatically.
    private static let projections: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.countLimit = 256
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()

    private let socket = CodexSocket()
    private let path: String
    private var ready = false
    private var nextID = 0
    private var pending: CheckedContinuation<Row, Error>?

    init(path: String) {
        self.path = path
        socket.onMessage = { [weak self] in self?.receive($0) }
        socket.onClose = { [weak self] in self?.close(error: $0) }
    }

    func close(error: Error = CancellationError()) {
        ready = false
        socket.close()
        pending?.resume(throwing: error)
        pending = nil
    }

    private func receive(_ data: Data) {
        guard let message = try? JSONSerialization.jsonObject(with: data) as? Row,
              message["method"] == nil, message["id"] as? Int == nextID else { return }
        defer { pending = nil }
        if let result = message["result"] as? Row {
            pending?.resume(returning: result)
        } else {
            let error = message["error"] as? Row
            pending?.resume(throwing: IntegrationError(message: error?["message"] as? String ?? "Invalid Codex history reply."))
        }
    }

    func request(_ method: String, _ params: Row) async throws -> Row {
        try Task.checkCancellation()
        if !ready {
            try await socket.connect(path: path)
            _ = try await send("initialize", ["clientInfo": ["name": "diffs", "title": "Diffs", "version": "1.0"],
                                             "capabilities": ["experimentalApi": true,
                                                 "optOutNotificationMethods": Self.unusedNotifications + ["item/commandExecution/outputDelta"]]])
            socket.send(Data(#"{"method":"initialized"}"#.utf8))
            ready = true
        }
        return try await send(method, params)
    }

    private func send(_ method: String, _ params: Row) async throws -> Row {
        nextID += 1
        let id = nextID
        let data = try JSONSerialization.data(withJSONObject: ["id": id, "method": method, "params": params])
        let timeout = Task {
            try await Task.sleep(for: .seconds(15))
            if id == self.nextID { self.close(error: IntegrationError(message: "Codex history timed out.")) }
        }
        defer { timeout.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                socket.send(data)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                if self?.nextID == id { self?.close() }
            }
        }
    }

    struct Page {
        var rows: [Row]
        var next: String?
        var revision: String?
    }

    func turns(_ thread: String, cursor: String?, limit: Int, headersOnly: Bool = false) async throws -> Page {
        var size = limit
        var headers = headersOnly
        while true {
            var params: Row = ["threadId": thread, "limit": size, "sortDirection": "desc",
                               "itemsView": headers ? "notLoaded" : "summary", "deferImages": true]
            params["cursor"] = cursor
            do {
                let result = try await request("thread/turns/list", params)
                guard let rows = result["data"] as? [Row] else { throw IntegrationError(message: "Missing Codex turns.") }
                return Page(rows: rows, next: result["nextCursor"] as? String, revision: result["itemsRevision"] as? String)
            } catch is CodexSocket.Oversized {
                if size > 1 { size /= 2 }
                else if !headers { headers = true }
                else { throw CodexSocket.Oversized() }
            } catch let error as IntegrationError where error.message.localizedStandardContains("not materialized") {
                return Page(rows: [])
            }
        }
    }

    func items(_ thread: String, turn: String) async throws -> [Row] {
        let prefix = try await scan(thread, turn: turn, reverse: false)
        guard prefix.blocked else { return prefix.items }
        // One item cannot be split by the API. Recover the rest from the
        // opposite direction, never resubmit a live operation.
        let suffix = try await scan(thread, turn: turn, reverse: true)
        if !suffix.blocked { return suffix.items.reversed() }
        let marker: Row = ["type": "agentMessage", "id": turn + ".unavailable",
                           "text": "[Part of this turn exceeds Codex’s message limit.]"]
        return prefix.items + [marker] + suffix.items.reversed()
    }

    private func scan(_ thread: String, turn: String, reverse: Bool) async throws -> (items: [Row], blocked: Bool) {
        var result: [Row] = []
        var cursor: String?
        var seen = Set<String>()
        var size = 20
        while true {
            var params: Row = ["threadId": thread, "turnId": turn, "limit": size, "sortDirection": reverse ? "desc" : "asc",
                               "deferImages": true, "deferOutput": ["commandExecution": true, "mcpToolCall": true]]
            params["cursor"] = cursor
            do {
                let page = try await request("thread/items/list", params)
                guard let entries = page["data"] as? [Row] else { throw IntegrationError(message: "Missing Codex items.") }
                result += entries.compactMap { ($0["item"] as? Row).flatMap(CodexTranscript.displayItem) }
                guard let next = page["nextCursor"] as? String else { return (result, false) }
                guard seen.insert(next).inserted else { throw IntegrationError(message: "Codex item cursor did not advance.") }
                cursor = next
            } catch is CodexSocket.Oversized {
                if size == 1 { return (result, true) }
                size /= 2
            }
        }
    }
}

extension CodexHistoryReader {
    /// Fill in only the selected turns. Summaries omit steers, intermediate
    /// replies, tools, generated images and sometimes the entire metadata list.
    func hydrate(_ page: Page, thread: String, home: URL) async throws -> [Row] {
        let completed = page.rows.compactMap { $0["status"] as? String == "completed" ? $0["id"] as? String : nil }
        let revision = page.revision ?? ""
        func key(_ turn: String) -> NSString { "\(home.path)/\(thread)/\(revision)/\(turn)" as NSString }
        var saved: [String: Data] = [:]
        for id in completed where !revision.isEmpty {
            saved[id] = Self.projections.object(forKey: key(id)) as Data?
        }
        let missing = completed.filter { saved[$0] == nil }
        if !missing.isEmpty {
            let fresh = await CodexSavedItems.read(home: home, thread: thread, turns: missing, revision: revision)
            for (id, bytes) in fresh {
                Self.projections.setObject(bytes as NSData, forKey: key(id), cost: bytes.count)
                saved[id] = bytes
            }
        }
        var rows: [Row] = []
        for var turn in page.rows {
            try Task.checkCancellation()
            guard let id = turn["id"] as? String else { continue }
            let summary = turn["items"] as? [Row] ?? []
            if let data = saved[id], let items = try? JSONSerialization.jsonObject(with: data) as? [Row],
               Set(summary.compactMap { $0["id"] as? String }).isSubset(of: Set(items.compactMap { $0["id"] as? String })) {
                turn["items"] = items.compactMap(CodexTranscript.displayItem)
            } else {
                let details = try await items(thread, turn: id)
                turn["items"] = details.isEmpty ? summary.compactMap(CodexTranscript.displayItem) : details
            }
            rows.append(turn.filter { ["id", "status", "items"].contains($0.key) })
        }
        return rows.reversed()
    }

    func item(thread: String, turn: String, id: String, deferred: Bool) async throws -> Row? {
        var params: Row = ["threadId": thread, "turnId": turn, "itemIds": [id], "deferImages": deferred]
        if deferred { params["deferOutput"] = ["commandExecution": true, "mcpToolCall": true] }
        let result = try await request("thread/items/read", params)
        return (result["data"] as? [Row])?.first?["item"] as? Row
    }

    func images(thread: String, prompt: Row, only index: Int? = nil) async throws -> [Data] {
        let parts = (prompt["content"] as? [Row] ?? []).filter {
            $0["type"] as? String == "localImage" || $0["type"] as? String == "image"
        }
        var originals: [Data] = []
        for (position, part) in parts.enumerated() where index == nil || position == index {
            if part["type"] as? String == "localImage", let path = part["path"] as? String {
                originals.append(try Data(contentsOf: URL(filePath: path)))
                continue
            }
            var url = part["url"] as? String
            if let ref = part["imageRef"] as? Row {
                var params = ref.filter { ["turnId", "itemId", "index", "sourceKey"].contains($0.key) }
                params["threadId"] = thread
                url = try await request("thread/images/read", params)["url"] as? String
            }
            guard let url, let data = CodexTranscript.imageData(fromDataURL: url) else {
                throw IntegrationError(message: "This message’s original image isn’t available to resend.")
            }
            originals.append(data)
        }
        return originals
    }
}
