import Darwin
import Foundation

/// Local history only: live agent state comes from Claude's background sessions.
/// File work stays off the main actor; unchanged transcripts and rename files reuse their metadata.
actor ClaudeSessionHistory {
    private struct Stamp: Equatable {
        let size: Int
        let modified: Date
    }

    private struct File {
        let url: URL
        let stamp: Stamp
        var sessionID: String { url.deletingPathExtension().lastPathComponent }
        var titleURL: URL { url.deletingPathExtension().appending(path: "custom-title.json") }
    }

    private struct Cached {
        let transcript: Stamp
        let rename: Stamp?
        let metadata: ClaudeSessionMetadata?
    }

    private static let windowSize = 64 * 1024
    private let configDirectory: URL
    private let projects: URL
    private var cache: [URL: Cached] = [:]
    private var locations: [String: URL] = [:]
    /// The newest records found in each transcript, as saved by the last launch at first.
    private lazy var recordScans = Self.savedScans(in: savedScansFile)
    /// Where the record scans are saved across launches. Finding the records
    /// reads each transcript through, gigabytes in all for a long history, so
    /// a launch picks up from the saved scans and reads only what was appended.
    private let savedScansFile: URL
    private var savingScans: Task<Void, Never>?
    /// The edits and newest reply found in each subagent's transcript.
    private var subagentScans: [URL: JSONLines.Scan<SubagentScan>] = [:]
    /// Background Bash/Monitor tasks found in live sessions' transcripts (scanned on demand only).
    private var backgroundScans: [URL: JSONLines.Scan<BackgroundTaskScan>] = [:]
    private var recent: [URL: (stamp: Stamp, page: HistoryPage, stop: String?)] = [:]
    private struct PromptRange {
        let stamp: Stamp
        let records: [Range<UInt64>]
    }
    private var promptRanges: [URL: [String: PromptRange]] = [:]

    /// Transcripts' conversations up to a prompt some turns back, so a reload
    /// reads only the turns after it. Claude only appends records, so the chain
    /// behind a record never changes: one holds for as long as its prompt stays
    /// in the chain, which only a rewind past it ends. Least recently used first.
    private var settled: [(url: URL, history: SettledHistory)] = []

    init(configDirectory: URL, savedScansFile: URL = HostStorage.directory.appending(path: "claude-history-scans.json")) {
        self.configDirectory = configDirectory
        projects = configDirectory.appending(path: "projects", directoryHint: .isDirectory)
        self.savedScansFile = savedScansFile
    }

    func listThreads() throws -> [AgentThread] {
        // Stat the index first, then reuse cached metadata while loading all saved sessions.
        var files: [File] = []
        for folder in projectFolders() {
            try Task.checkCancellation()
            let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Self.fileKeys)) ?? []
            files.append(contentsOf: urls.compactMap { file(at: $0) })
        }
        files.sort {
            $0.stamp.modified == $1.stamp.modified ? $0.sessionID < $1.sessionID : $0.stamp.modified > $1.stamp.modified
        }
        var threads: [AgentThread] = []
        var seen: Set<String> = []
        for file in files {
            try Task.checkCancellation()
            guard !seen.contains(file.sessionID), let metadata = try metadata(for: file) else { continue }
            if let next = metadata.continuedIn, UUID(uuidString: next) != nil,
               let target = self.file(at: file.url.deletingLastPathComponent().appending(path: "\(next).jsonl")),
               target.stamp.size > 0 { continue }
            seen.insert(file.sessionID)
            locations[file.sessionID] = file.url
            threads.append(thread(file, metadata: metadata))
        }
        // Keep metadata (including filtered transcripts) only for files still on disk.
        // A fixed 50-entry limit caused larger histories to be reparsed on every refresh.
        let existing = Set(files.map(\.url))
        cache = cache.filter { existing.contains($0.key) }
        let scanCount = recordScans.count
        recordScans = recordScans.filter { existing.contains($0.key) }
        if recordScans.count != scanCount { saveScansLater() }
        backgroundScans = backgroundScans.filter { existing.contains($0.key) }
        // A subagent's files sit in a folder named after its session's transcript.
        let transcripts = Set(files.map(\.url.path))
        subagentScans = subagentScans.filter { url, _ in
            transcripts.contains(url.deletingLastPathComponent().deletingLastPathComponent().path + ".jsonl")
        }
        locations = locations.filter { seen.contains($0.key) }
        return threads
    }

    func readThread(_ id: String) throws -> AgentThread? {
        guard let file = locate(id), let metadata = try metadata(for: file) else { return nil }
        locations[id] = file.url
        return thread(file, metadata: metadata)
    }

    /// Active background Bash/Monitor tasks recorded in a live session's transcript, scanned incrementally on demand.
    func backgroundTasks(of id: String) -> [ClaudeBackgroundTaskRecord] {
        guard let file = locate(id) else { return [] }
        locations[id] = file.url
        var scan = backgroundScans[file.url] ?? JSONLines.Scan(BackgroundTaskScan())
        try? scan.read(file.url, size: file.stamp.size) { data, range, state in
            Self.recordBackgroundTasks(in: data, range, into: &state)
        }
        backgroundScans[file.url] = scan
        return scan.state.active.values.sorted { $0.startedAt > $1.startedAt }
    }

    /// Running Claude CLI sessions registered in `~/.claude/sessions/*.json` whose PID is still alive.
    func liveSessions() -> [String: (startedAt: Date, cwd: String)] {
        let dir = configDirectory.appending(path: "sessions", directoryHint: .isDirectory)
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        var result: [String: (startedAt: Date, cwd: String)] = [:]
        for url in urls where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let pid = (obj["pid"] as? NSNumber)?.int32Value, pid > 0, kill(pid, 0) == 0,
                  let sessionID = obj["sessionId"] as? String, UUID(uuidString: sessionID) != nil,
                  let startedMs = (obj["startedAt"] as? NSNumber)?.doubleValue else { continue }
            let startedAt = Date(timeIntervalSince1970: startedMs / 1000)
            let cwd = obj["cwd"] as? String ?? ""
            if let existing = result[sessionID], existing.startedAt >= startedAt { continue }
            result[sessionID] = (startedAt, cwd)
        }
        return result
    }

    func renameThread(_ id: String, to proposedTitle: String, directory: String, automatic: Bool = false) throws {
        guard UUID(uuidString: id) != nil else { throw IntegrationError(message: "Invalid Claude session identifier.") }
        let title = proposedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw IntegrationError(message: "Enter a name for this chat.") }
        guard let file = locate(id), let metadata = try metadata(for: file) else {
            throw IntegrationError(message: "This Claude chat needs saved history before it can be renamed. Send a prompt first.")
        }
        try Self.checkDirectory(of: metadata, is: directory)
        if automatic && metadata.isRenamed { throw CancellationError() }
        var record = try JSONSerialization.data(withJSONObject: ["type": "custom-title", "sessionId": id, "customTitle": title])
        record.append(10)
        let descriptor = open(file.url.path, O_WRONLY | O_APPEND | O_NOFOLLOW)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        try handle.write(contentsOf: record)
        cache[file.url] = nil
    }

    private static func checkDirectory(of metadata: ClaudeSessionMetadata, is directory: String) throws {
        guard URL(fileURLWithPath: metadata.directory).standardizedFileURL.resolvingSymlinksInPath()
            == URL(fileURLWithPath: directory).standardizedFileURL.resolvingSymlinksInPath() else {
            throw IntegrationError(message: "The Claude session's project directory changed. Refresh and try again.")
        }
    }

    func deleteThread(_ id: String, directory: String) throws {
        guard UUID(uuidString: id) != nil else { throw IntegrationError(message: "Invalid Claude session identifier.") }
        // A draft or a conversation already deleted elsewhere has nothing to remove.
        guard let file = locate(id), let metadata = try metadata(for: file) else { return }
        try Self.checkDirectory(of: metadata, is: directory)
        try FileManager.default.removeItem(at: file.url)
        let related = file.url.deletingPathExtension()
        if FileManager.default.fileExists(atPath: related.path) { try FileManager.default.removeItem(at: related) }
        cache[file.url] = nil
        recordScans[file.url] = nil
        backgroundScans[file.url] = nil
        settled.removeAll { $0.url == file.url }
        recent[file.url] = nil
        promptRanges[file.url] = nil
        locations[id] = nil
    }

    /// A session's whole conversation. Nil when Claude has no file for the session.
    func transcript(_ id: String) throws -> [TranscriptMessage]? {
        try locate(id).map { try conversation(of: $0, sidechain: false).messages }
    }

    // MARK: - Subagents

    /// A subagent a session's agent started, as Claude saves it beside the session.
    struct Subagent: Sendable {
        let agentID: String
        let title: String
        let updatedAt: Date
        /// Whether Claude marked it finished; one that never was either runs
        /// still or was stopped.
        let isFinished: Bool
        /// Whether its last turn was stopped before it reported back.
        let wasInterrupted: Bool
        /// The folders its edit tools changed files in.
        let edits: AgentEdits
        /// The model, effort and speed of its newest reply.
        let reply: ClaudeSessionMetadata.Reply?
    }

    /// What's read from a subagent's transcript as it grows.
    private struct SubagentScan {
        var edits = EditScan()
        var reply: ClaudeSessionMetadata.Reply?
    }

    /// The subagents a session's agent started, newest first.
    func subagents(of id: String) -> [Subagent] {
        guard let folder = subagentFolder(of: id),
              let urls = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Self.fileKeys) else { return [] }
        return urls.compactMap { url -> Subagent? in
            guard url.pathExtension == "jsonl", let agentID = Self.subagentID(inFileNamed: url.lastPathComponent),
                  let stamp = stamp(at: url), stamp.size > 0 else { return nil }
            return subagent(agentID, at: url, stamp: stamp, in: folder)
        }.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// One subagent a session's agent started, read from its own files only:
    /// a busy session can have started a hundred, and each one's changes
    /// refresh it alone.
    func subagent(of id: String, agentID: String) -> Subagent? {
        guard let folder = subagentFolder(of: id) else { return nil }
        let url = folder.appending(path: "agent-\(agentID).jsonl")
        guard Self.subagentID(inFileNamed: url.lastPathComponent) == agentID, let stamp = stamp(at: url), stamp.size > 0 else { return nil }
        return subagent(agentID, at: url, stamp: stamp, in: folder)
    }

    private func subagent(_ agentID: String, at url: URL, stamp: Stamp, in folder: URL) -> Subagent {
        let meta = (try? Data(contentsOf: folder.appending(path: "agent-\(agentID).meta.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let description = (meta["description"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let type = (meta["agentType"] as? String).map(Self.humanized)
        let isFinished = meta["finished"] as? Bool == true
        let scan = subagentScan(at: url, stamp: stamp)
        return Subagent(agentID: agentID, title: description.isEmpty ? type ?? "Subagent" : description,
                        updatedAt: stamp.modified, isFinished: isFinished,
                        wasInterrupted: !isFinished && Self.endsInterrupted(url, size: stamp.size),
                        edits: scan.edits.edits, reply: scan.reply)
    }

    /// Brings a subagent's edits and newest reply up to date, reading only what was appended since the last scan.
    private func subagentScan(at url: URL, stamp: Stamp) -> SubagentScan {
        var scan = subagentScans[url] ?? JSONLines.Scan(SubagentScan())
        try? scan.read(url, size: stamp.size) { data, range, state in
            Self.recordEdits(in: data, range, into: &state.edits)
            state.reply = ClaudeSessionMetadata.latestReply(after: state.reply, appended: Self.linesNewestFirst(in: data, range))
        }
        subagentScans[url] = scan
        return scan.state
    }

    /// Claude ends a stopped turn with an interruption notice as its last prompt.
    /// Only that prompt counts: a working subagent's latest tool call or result
    /// can quote the notice too. Its record is short, so a longer last line,
    /// cut off by the window, never is one.
    private static func endsInterrupted(_ url: URL, size: Int) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        try? handle.seek(toOffset: UInt64(max(0, size - 4096)))
        let tail = (try? handle.readToEnd()) ?? Data()
        guard let last = tail.split(separator: 10).last,
              let record = try? JSONSerialization.jsonObject(with: last) as? [String: Any],
              record["type"] as? String == "user",
              let message = record["message"] as? [String: Any] else { return false }
        return ClaudeTranscript.isInterruption(message["content"])
    }

    /// The agent ID in the name of one of a subagent's files, such as `agent-a03f….jsonl`.
    static func subagentID(inFileNamed name: String) -> String? {
        guard name.hasPrefix("agent-"), let id = name.dropFirst("agent-".count).split(separator: ".").first,
              !id.isEmpty, id.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        return String(id)
    }

    private func subagentFolder(of id: String) -> URL? {
        locate(id).map { $0.url.deletingPathExtension().appending(path: "subagents", directoryHint: .isDirectory) }
    }

    /// Follow only the requested part of the active branch, newest first.
    func page(_ id: String, agentID: String? = nil, before: HistoryCursor? = nil) throws -> (page: HistoryPage, stop: String?)? {
        let file: File
        if let agentID {
            guard let url = subagentFolder(of: id)?.appending(path: "agent-\(agentID).jsonl"),
                  let stamp = stamp(at: url) else { return nil }
            file = File(url: url, stamp: stamp)
        } else {
            guard let saved = locate(id) else { return nil }
            file = saved
        }
        if before == nil, let cached = recent[file.url], cached.stamp == file.stamp { return (cached.page, cached.stop) }
        let read = try chain(of: file, sidechain: agentID != nil, before: before, limit: HistoryPage.turns)
        let page = HistoryPage(messages: ClaudeTranscript.messages(fromLines: read.lines, sidechain: agentID != nil), before: read.before)
        let stop = read.lines.reversed().lazy.compactMap(ClaudeTranscript.stopID).first
        if before == nil {
            if recent.count >= 16, let first = recent.keys.first { recent[first] = nil }
            if page.messages.count <= 512, let size = try? PropertyListEncoder().encode(page.messages).count, size <= 1_048_576 {
                recent[file.url] = (file.stamp, page, stop)
            }
        }
        return (page, stop)
    }

    /// Original attachments stay at full quality when the edited text is resent.
    func promptImages(_ id: String, messageID: String, agentID: String? = nil, only index: Int? = nil) throws -> [Data] {
        let file: File
        if let agentID {
            guard let url = subagentFolder(of: id)?.appending(path: "agent-\(agentID).jsonl"),
                  let stamp = stamp(at: url) else { return [] }
            file = File(url: url, stamp: stamp)
        } else {
            guard let saved = locate(id) else { return [] }
            file = saved
        }
        let sidechain = agentID != nil
        let lines: [Data]
        if let saved = promptRanges[file.url]?[messageID], saved.stamp == file.stamp {
            let handle = try FileHandle(forReadingFrom: file.url)
            defer { try? handle.close() }
            lines = try saved.records.map { range in
                try handle.seek(toOffset: range.lowerBound)
                return try handle.read(upToCount: range.count) ?? Data()
            }
        } else {
            lines = try chain(of: file, sidechain: sidechain, to: messageID, attachmentsOnly: true).lines
        }
        var foundPrompt = false
        var images: [String] = []
        var referencedFiles: [URL] = []
        var embeddedFiles: [String: String] = [:]
        for line in lines {
            // Only the prompt and what follows it are parsed.
            guard foundPrompt || ClaudeTranscript.startsTurn(line, sidechain: sidechain),
                  let record = try JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            if ClaudeTranscript.startsTurn(line, sidechain: sidechain) {
                if foundPrompt { break }
                foundPrompt = ClaudeTranscript.isPrompt(record, shownAs: messageID)
                if foundPrompt {
                    let content = (record["message"] as? [String: Any])?["content"]
                        ?? (record["attachment"] as? [String: Any])?["prompt"]
                    referencedFiles = PromptAttachments.references(in: ClaudeTranscript.prompt(content)?.text ?? "").files
                }
            }
            if foundPrompt {
                let embedded = ClaudeTranscript.encodedImages(in: record)
                if let filename = (record["attachment"] as? [String: Any])?["filename"] as? String,
                   let file = referencedFiles.first(where: { $0.path == filename || $0.lastPathComponent == filename }),
                   let data = embedded.first {
                    embeddedFiles[file.path] = data
                } else {
                    images += embedded
                }
            }
        }
        // Prefer Claude's embedded originals, falling back to the referenced
        // files in send order when it embedded only some or none of them.
        if !images.isEmpty || referencedFiles.isEmpty {
            if let index {
                guard images.indices.contains(index) else { return [] }
                images = [images[index]]
            }
            return try images.map {
                guard let data = Data(base64Encoded: $0) else { throw IntegrationError(message: "An attached image is unreadable.") }
                return data
            }
        }
        if let index {
            guard referencedFiles.indices.contains(index) else { return [] }
            referencedFiles = [referencedFiles[index]]
        }
        do {
            return try referencedFiles.map { url in
                if let encoded = embeddedFiles[url.path], let data = Data(base64Encoded: encoded) { return data }
                return try Data(contentsOf: url)
            }
        }
        catch { throw IntegrationError(message: "An attached image is no longer available. Attach it again to edit this message.") }
    }

    /// The turns after a transcript's settled history: at least this many, and
    /// fewer than twice as many, once it has that many. Only the latest turn
    /// still changes, and rewinding past them reads the whole chain again.
    private static let unsettledTurns = 3
    /// How many transcripts keep a settled history.
    private static let settledLimit = 16

    /// A transcript's conversation, and the lines read for it: those after
    /// its settled history, or all of them when it has none. Transcripts can
    /// grow to many megabytes of request records, so as one changes, only its
    /// newest turns are read again.
    private func conversation(of file: File, sidechain: Bool) throws -> (messages: [TranscriptMessage], lines: [Data]) {
        let earlier = settled.last { $0.url == file.url }?.history
        let read = try chain(of: file, sidechain: sidechain, to: earlier?.promptID)
        let recent = ClaudeTranscript.messages(fromLines: read.lines, sidechain: sidechain)
        let messages = if let earlier, read.reachedBoundary { earlier.messages + recent } else { recent }
        settled.removeAll { $0.url == file.url }
        // A prompt starts a message of its own, and nothing after it changes the
        // messages before it, so those stand for the lines before it.
        if read.promptIDs.count >= (read.reachedBoundary ? 2 : 1) * Self.unsettledTurns,
           case let promptID = read.promptIDs[read.promptIDs.count - Self.unsettledTurns],
           let index = messages.lastIndex(where: { $0.id == promptID }) {
            settled.append((file.url, SettledHistory(promptID: promptID, messages: Array(messages[..<index]))))
        } else if let earlier, read.reachedBoundary {
            settled.append((file.url, earlier))
        }
        if settled.count > Self.settledLimit { settled.removeFirst() }
        return (messages, read.lines)
    }

    /// The lines of Claude's active parent chain, oldest first, back to its
    /// first record or else to `boundary`, a prompt whose line is the first
    /// one kept, with the IDs of the prompts among them, which start turns.
    /// They're read backwards a window at a time.
    /// A subagent's file holds only sidechain records, which a session's skips.
    private func chain(of file: File, sidechain: Bool, to boundary: String? = nil,
                       before: HistoryCursor? = nil, limit: Int? = nil, attachmentsOnly: Bool = false) throws
        -> (lines: [Data], promptIDs: [String], reachedBoundary: Bool, before: HistoryCursor?) {
        let handle = try FileHandle(forReadingFrom: file.url)
        defer { try? handle.close() }
        var lines: [Data] = []
        var promptIDs: [String] = []
        var reachedBoundary = false
        var hasLeaf = false
        var expectedID: String?
        var offset = UInt64(file.stamp.size)
        var older: HistoryCursor?
        var attachmentRanges: [Range<UInt64>] = []
        if case .claude(let end, let parent) = before {
            guard end <= offset else { throw IntegrationError(message: "Claude history changed. Reload the conversation.") }
            offset = end
            expectedID = parent
            hasLeaf = true
        }
        // The pieces read so far of a line that starts in an earlier window, in
        // file order. They're joined once the line is whole, as a tool result can
        // span many windows.
        var partialLine: [Data] = []
        /// Follow Claude's active parent chain, skipping discarded branches.
        /// A native rewind writes an explicit leaf even before the next prompt.
        let decoder = JSONDecoder()
        func add(_ line: Data, at start: UInt64) -> Bool {
            guard !line.isEmpty, let record = try? decoder.decode(ChainLink.self, from: line),
                  record.isSidechain == sidechain else { return false }
            if !hasLeaf, record.type == "last-prompt", record.hasLeaf {
                expectedID = record.leafID
                hasLeaf = true
                return expectedID == nil
            }
            guard let uuid = record.id, record.hasParent else { return false }
            if !hasLeaf { expectedID = uuid; hasLeaf = true }
            guard uuid == expectedID else { return false }
            let isResult = record.type == "user" && line.range(of: ClaudeTranscript.toolResultMarker) != nil
            let range = start..<(start + UInt64(line.count))
            let isPrompt = !isResult && (record.type == "user" || record.type == "attachment")
                && ClaudeTranscript.startsTurn(line, sidechain: sidechain)
            if isPrompt {
                if promptRanges.count > 32 { promptRanges.removeAll() }
                if (promptRanges[file.url]?.count ?? 0) >= 512 { promptRanges[file.url] = nil }
                promptRanges[file.url, default: [:]][uuid] = PromptRange(stamp: file.stamp, records: [range] + attachmentRanges.reversed())
                attachmentRanges.removeAll()
            } else if record.type == "attachment" { attachmentRanges.append(range) }
            if !isResult && (!attachmentsOnly || isPrompt || record.type == "attachment") { lines.append(line) }
            // A compaction starts a chain of its own; its logical parent ends the one active until then.
            if record.isCompaction { expectedID = record.logicalParentID; return expectedID == nil }
            expectedID = record.parentID
            // A prompt steered into a turn is saved as an attachment and doesn't start one.
            if record.type == "user", isPrompt {
                promptIDs.append(uuid)
                if let limit, promptIDs.count >= limit, let expectedID, start > 0 {
                    older = .claude(offset: start, parent: expectedID)
                    return true
                }
            }
            reachedBoundary = uuid == boundary
            if attachmentsOnly, isPrompt, let boundary, boundary.hasPrefix(ClaudeTranscript.livePromptPrefix),
               let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                reachedBoundary = ClaudeTranscript.isPrompt(object, shownAs: boundary)
            }
            if attachmentsOnly && isPrompt && !reachedBoundary { lines.removeAll() }
            return expectedID == nil || reachedBoundary
        }
        var isDone = false
        scan: while offset > 0 {
            try Task.checkCancellation()
            let count = min(UInt64(Self.windowSize), offset)
            offset -= count
            try handle.seek(toOffset: offset)
            let data = try handle.read(upToCount: Int(count)) ?? Data()
            // Lines are found with a byte search and each is copied once, whole:
            // splitting the window and appending pieces byte by byte took most
            // of a cold open's time on transcripts of many megabytes.
            let found = data.withUnsafeBytes { window -> Bool in
                var newlines: [Int] = []
                if let base = window.baseAddress {
                    var cursor = 0
                    while cursor < window.count, let newline = memchr(base + cursor, 10, window.count - cursor) {
                        cursor = base.distance(to: UnsafeRawPointer(newline)) + 1
                        newlines.append(cursor - 1)
                    }
                }
                guard var end = newlines.last else {
                    partialLine.insert(data, at: 0)
                    return false
                }
                func line(_ range: Range<Int>) -> Data { Data(UnsafeRawBufferPointer(rebasing: window[range])) }
                // The window's last piece finishes the line carried over from later windows.
                if add(Self.joined([line(end + 1 ..< window.count)] + partialLine), at: offset + UInt64(end + 1)) { return true }
                for newline in newlines.dropLast().reversed() {
                    if add(line(newline + 1 ..< end), at: offset + UInt64(newline + 1)) { return true }
                    end = newline
                }
                partialLine = [line(0 ..< end)]
                return false
            }
            if found { isDone = true; break scan }
        }
        if offset == 0, !isDone {
            _ = add(Self.joined(partialLine), at: 0)
        }
        return (lines.reversed(), promptIDs.reversed(), reachedBoundary, older)
    }

    /// The pieces as one line, copied into storage sized for all of them.
    private static func joined(_ pieces: [Data]) -> Data {
        var line = Data(capacity: pieces.reduce(0) { $0 + $1.count })
        for piece in pieces { line.append(piece) }
        return line
    }

    private static let fileKeys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]

    private func projectFolders() -> [URL] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        return ((try? FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: keys)) ?? []).filter {
            guard let values = try? $0.resourceValues(forKeys: Set(keys)) else { return false }
            return values.isDirectory == true && values.isSymbolicLink != true
        }
    }

    private func file(at url: URL) -> File? {
        guard url.pathExtension == "jsonl", UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
              let stamp = stamp(at: url), stamp.size > 0 else { return nil }
        return File(url: url, stamp: stamp)
    }

    private func stamp(at url: URL) -> Stamp? {
        guard let values = try? url.resourceValues(forKeys: Set(Self.fileKeys)),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, let modified = values.contentModificationDate else { return nil }
        return Stamp(size: size, modified: modified)
    }

    private func locate(_ id: String) -> File? {
        guard UUID(uuidString: id) != nil else { return nil }
        if let url = locations[id], let file = file(at: URL(fileURLWithPath: url.path)) { return file }
        for folder in projectFolders() {
            if let file = file(at: folder.appending(path: "\(id).jsonl")) { return file }
        }
        return nil
    }

    private func metadata(for file: File) throws -> ClaudeSessionMetadata? {
        let renameStamp = stamp(at: file.titleURL)
        if let cached = cache[file.url], cached.transcript == file.stamp, cached.rename == renameStamp { return cached.metadata }
        guard let handle = try? FileHandle(forReadingFrom: file.url) else { return nil }
        defer { try? handle.close() }
        let head = try handle.read(upToCount: Self.windowSize) ?? Data()
        var tail = head
        if file.stamp.size > Self.windowSize {
            try handle.seek(toOffset: UInt64(file.stamp.size - Self.windowSize))
            tail = try handle.read(upToCount: Self.windowSize) ?? Data()
        }
        var renamedTitle: String?
        if let renameStamp, renameStamp.size <= Self.windowSize,
           let data = try? Data(contentsOf: file.titleURL),
           let record = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let title = record["customTitle"] as? String {
            let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty { renamedTitle = String(title.prefix(200)) }
        }
        let firstLine = head.prefix { $0 != 10 }
        let sidechain = ((try? JSONSerialization.jsonObject(with: Data(firstLine))) as? [String: Any])?["isSidechain"] as? Bool == true
        guard !sidechain else {
            cache[file.url] = Cached(transcript: file.stamp, rename: renameStamp, metadata: nil)
            return nil
        }
        let latest = try latestRecords(of: file)
        var metadata = ClaudeSessionMetadata.parse(
            head: String(decoding: head, as: UTF8.self), tail: String(decoding: tail, as: UTF8.self),
            renamedTitle: renamedTitle, latest: latest
        )
        // Background sessions first record a readable AI title, then replace it with their lowercase agent name.
        // A name someone gave the session is kept, even when Claude also took it as the agent name.
        if let agentName = metadata?.agentName, metadata?.title == agentName, metadata?.isRenamed == false {
            metadata?.title = latest.firstAITitle.flatMap { $0 == agentName ? nil : $0 } ?? Self.humanized(agentName)
        }
        cache[file.url] = Cached(transcript: file.stamp, rename: renameStamp, metadata: metadata)
        return metadata
    }

    /// Brings a transcript's newest records up to date, reading only what was appended since the last scan,
    /// as saved from an earlier launch too. A transcript's first scan reads it through for its edits.
    private func latestRecords(of file: File) throws -> ClaudeSessionMetadata.Latest {
        var scan = recordScans[file.url] ?? JSONLines.Scan(ClaudeSessionMetadata.Latest())
        try scan.read(file.url, size: file.stamp.size) { data, range, latest in
            if latest.firstAITitle == nil {
                latest.firstAITitle = Self.record(ofType: "ai-title", key: "aiTitle", in: data, range, last: false).map { String($0.prefix(200)) }
            }
            let title = { (type: String, key: String) in Self.record(ofType: type, key: key, in: data, range, last: true).map { String($0.prefix(200)) } }
            latest.customTitle = title("custom-title", "customTitle") ?? latest.customTitle
            latest.aiTitle = title("ai-title", "aiTitle") ?? latest.aiTitle
            latest.agentName = title("agent-name", "agentName") ?? latest.agentName
            latest.lastPrompt = Self.record(ofType: "last-prompt", key: "lastPrompt", in: data, range, last: true) ?? latest.lastPrompt
            latest.permissionMode = Self.record(ofType: "permission-mode", key: "permissionMode", in: data, range, last: true) ?? latest.permissionMode
            // Claude records the folder a session moves into, and within the tool's
            // result the one leaving a worktree restored; whichever it did last wins.
            var move: String?
            JSONLines.forEachLine(containing: #"Cwd":""#, in: data, range, newestFirst: true) { line in
                let text = String(decoding: data[line], as: UTF8.self)
                move = ["relocatedCwd", "restoredCwd"]
                    .compactMap { key in text.range(of: "\"\(key)\"", options: .backwards).map { ($0.lowerBound, key) } }
                    .max { $0.0 < $1.0 }
                    .flatMap { ClaudeSessionMetadata.string($0.1, in: text, last: true) }
                return move == nil
            }
            latest.worktreeDirectory = move ?? latest.worktreeDirectory
            // A record's own folder is its last `cwd`: the context some carry before it names others.
            JSONLines.forEachLine(containing: Self.cwdMarker, in: data, range, newestFirst: true) { line in
                latest.cwd = JSONLines.string(after: Self.cwdMarker, in: data, line, last: true) ?? latest.cwd
                return false
            }
            Self.recordEdits(in: data, range, into: &latest.edits)
            latest.activity = ClaudeSessionMetadata.latestActivity(after: latest.activity, appended: Self.linesNewestFirst(in: data, range))
            latest.reply = ClaudeSessionMetadata.latestReply(after: latest.reply, appended: Self.linesNewestFirst(in: data, range))
        }
        recordScans[file.url] = scan
        saveScansLater()
        return scan.state
    }

    // MARK: - Saved scans

    /// The saved record scans by transcript path.
    private struct SavedScans: Codable {
        var version = ClaudeSessionMetadata.Latest.savedVersion
        var scans: [String: JSONLines.Scan<ClaudeSessionMetadata.Latest>]
    }

    private static func savedScans(in file: URL) -> [URL: JSONLines.Scan<ClaudeSessionMetadata.Latest>] {
        guard let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(SavedScans.self, from: data),
              saved.version == ClaudeSessionMetadata.Latest.savedVersion else { return [:] }
        return Dictionary(uniqueKeysWithValues: saved.scans.map { (URL(fileURLWithPath: $0.key), $0.value) })
    }

    /// Saves the scans a while later, together with the changes that follow,
    /// as running sessions append to their transcripts all the time. Scans
    /// not saved by quit only mean the next launch reads a little more.
    private func saveScansLater() {
        guard savingScans == nil else { return }
        savingScans = Task {
            try? await Task.sleep(for: .seconds(10))
            savingScans = nil
            let saved = SavedScans(scans: Dictionary(uniqueKeysWithValues: recordScans.map { ($0.key.path, $0.value) }))
            guard let data = try? JSONEncoder().encode(saved) else { return }
            try? FileManager.default.createDirectory(at: savedScansFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: savedScansFile, options: .atomic)
        }
    }

    // MARK: - Edits

    private static let cwdMarker = #""cwd":""#
    private static let timestampMarker = #""timestamp":""#

    /// Claude's edit tools as their calls are recorded, each with the input
    /// naming the file it changes. Only a record's own keys appear unescaped,
    /// so file contents quoting these never match.
    private static let editTools: [(call: String, path: String)] = [
        (#""name":"Edit","input":{"#, #""file_path":""#),
        (#""name":"MultiEdit","input":{"#, #""file_path":""#),
        (#""name":"Write","input":{"#, #""file_path":""#),
        (#""name":"NotebookEdit","input":{"#, #""notebook_path":""#),
    ]

    /// What edit tools and shell commands changed among the lines in `range`,
    /// each at the time of its record. Claude repeats calls in records of
    /// requests, which have no time and are skipped. `range` starts a line.
    private static func recordEdits(in data: Data, _ range: Range<Int>, into scan: inout EditScan) {
        for tool in editTools {
            JSONLines.forEachLine(containing: tool.call, in: data, range, newestFirst: false) { line in
                guard let call = JSONLines.position(of: tool.call, in: data, line),
                      let path = JSONLines.string(after: tool.path, in: data, call..<line.upperBound),
                      let date = JSONLines.string(after: timestampMarker, in: data, line).flatMap(JSONLines.date) else { return true }
                scan.edits.record(file: path, at: date)
                return true
            }
        }
        recordCommands(in: data, range, into: &scan)
    }

    private static let shellCall = #""name":"Bash","input":{"command":""#
    private static let toolResultMarker = #""tool_use_id":""#

    /// Reads the shell commands among the lines in `range` that might commit,
    /// push or open a pull request, and records each once its result, which
    /// can come in a later read, names what it opened.
    private static func recordCommands(in data: Data, _ range: Range<Int>, into scan: inout EditScan) {
        JSONLines.forEachLine(containing: shellCall, in: data, range, newestFirst: false) { line in
            guard let call = JSONLines.position(of: shellCall, in: data, line),
                  let id = JSONLines.string(after: #""id":""#, in: data, line.lowerBound..<call, last: true),
                  JSONLines.position(of: timestampMarker, in: data, line) != nil,
                  let script = JSONLines.string(after: shellCall, in: data, line),
                  AgentShellCommand.mightMatter(script) else { return true }
            scan.commands[id] = AgentShellCommand(script, directory: JSONLines.string(after: cwdMarker, in: data, line, last: true))
            return true
        }
        guard !scan.commands.isEmpty else { return }
        JSONLines.forEachLine(containing: toolResultMarker, in: data, range, newestFirst: false) { line in
            guard let id = JSONLines.string(after: toolResultMarker, in: data, line), let command = scan.commands[id],
                  let record = (try? JSONSerialization.jsonObject(with: data[line])) as? [String: Any],
                  let result = record["toolUseResult"],
                  let date = (record["timestamp"] as? String).flatMap(JSONLines.date) else { return true }
            let output = (result as? [String: Any])?["stdout"] as? String ?? result as? String ?? ""
            scan.edits.record(command, output: output, at: date)
            scan.commands[id] = nil
            return !scan.commands.isEmpty
        }
    }

    // MARK: - Background tasks

    private static let bashToolMarker = #""name":"Bash""#
    private static let monitorToolMarker = #""name":"Monitor""#
    private static let backgroundTaskIDMarker = #""backgroundTaskId""#
    private static let monitorStartedMarker = "Monitor started (task "
    private static let taskNotificationMarker = "<task-notification>"
    private static let stoppedTaskMarker = "Successfully stopped task:"

    /// Incrementally tracks background `Bash` and `Monitor` tasks in `range`:
    /// started when a `tool_result` carries `backgroundTaskId` (or Monitor's `taskId`),
    /// ended when a `<task-notification>` reports status/expiry or `TaskStop` stops it.
    private static func recordBackgroundTasks(in data: Data, _ range: Range<Int>, into scan: inout BackgroundTaskScan) {
        // 1. Capture Bash and Monitor tool_use inputs so we have their command, description and cwd.
        for marker in [bashToolMarker, monitorToolMarker] {
            JSONLines.forEachLine(containing: marker, in: data, range, newestFirst: false) { line in
                guard JSONLines.position(of: timestampMarker, in: data, line) != nil,
                      let record = (try? JSONSerialization.jsonObject(with: data[line])) as? [String: Any],
                      record["type"] as? String == "assistant",
                      let content = (record["message"] as? [String: Any])?["content"] as? [[String: Any]] else { return true }
                let cwd = record["cwd"] as? String
                for block in content where block["type"] as? String == "tool_use" {
                    guard let name = block["name"] as? String, name == "Bash" || name == "Monitor",
                          let id = block["id"] as? String,
                          let input = block["input"] as? [String: Any],
                          let command = input["command"] as? String else { continue }
                    let description = (input["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    scan.recordPending(id, call: BackgroundTaskScan.PendingCall(
                        command: command,
                        description: description?.isEmpty == false ? description : nil,
                        directory: cwd,
                        isMonitor: name == "Monitor"
                    ))
                }
                return true
            }
        }

        // 2. Match tool_result records that started a background Bash or Monitor task.
        for marker in [backgroundTaskIDMarker, monitorStartedMarker] {
            JSONLines.forEachLine(containing: marker, in: data, range, newestFirst: false) { line in
                guard JSONLines.position(of: timestampMarker, in: data, line) != nil,
                      let record = (try? JSONSerialization.jsonObject(with: data[line])) as? [String: Any],
                      record["type"] as? String == "user",
                      let result = record["toolUseResult"] as? [String: Any] else { return true }
                let contentBlocks = (record["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
                let backgroundID = result["backgroundTaskId"] as? String ?? ""
                let isMonitor = backgroundID.isEmpty
                let taskID = isMonitor ? (result["taskId"] as? String ?? "") : backgroundID
                guard !taskID.isEmpty, scan.active[taskID] == nil else { return true }
                // A result naming the task takes precedence over other pending calls in the same record.
                let results = contentBlocks.filter { $0["type"] as? String == "tool_result" }
                var candidates = results
                if results.count > 1 {
                    candidates = results.filter { Self.toolResultText(in: $0).contains(taskID) }
                }
                if candidates.isEmpty {
                    candidates = results.filter { block in
                        guard let id = block["tool_use_id"] as? String else { return false }
                        return scan.pendingCalls[id] != nil
                    }
                }
                let toolResultBlock = candidates.count == 1 ? candidates.first : nil
                let toolUseID = toolResultBlock?["tool_use_id"] as? String
                let resultText = toolResultBlock.map(Self.toolResultText) ?? ""

                if isMonitor, toolUseID.flatMap({ scan.pendingCalls[$0]?.isMonitor }) != true,
                   !resultText.contains(monitorStartedMarker) { return true }
                let pending = toolUseID.flatMap { scan.pendingCalls.removeValue(forKey: $0) }

                let command = pending?.command ?? ""
                let title = pending?.description ?? AgentBackgroundSession.fallbackTitle(forCommand: command)
                let directory = pending?.directory ?? record["cwd"] as? String ?? ""
                let timestamp = (record["timestamp"] as? String).flatMap(JSONLines.date) ?? .now
                let outputFilePath = Self.extractOutputPath(from: resultText)
                scan.active[taskID] = ClaudeBackgroundTaskRecord(
                    taskID: taskID,
                    toolUseID: toolUseID,
                    title: title,
                    command: command,
                    directory: directory,
                    startedAt: timestamp,
                    outputFilePath: outputFilePath,
                    isMonitor: isMonitor
                )
                return true
            }
        }
        scan.trimPending()

        // 3. Remove tasks that finished, expired, or were stopped.
        guard !scan.active.isEmpty else { return }
        JSONLines.forEachLine(containing: taskNotificationMarker, in: data, range, newestFirst: false) { line in
            guard let record = (try? JSONSerialization.jsonObject(with: data[line])) as? [String: Any],
                  let type = record["type"] as? String,
                  ["queue-operation", "attachment", "user"].contains(type) else { return true }
            let text: String?
            switch type {
            case "queue-operation":
                text = record["content"] as? String
            case "attachment":
                text = (record["attachment"] as? [String: Any])?["prompt"] as? String
            case "user":
                let content = (record["message"] as? [String: Any])?["content"]
                text = content as? String
                    ?? (content as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: "\n")
            default:
                text = nil
            }
            guard let text, text.contains(taskNotificationMarker) else { return true }
            for chunk in text.split(separator: "</task-notification>") {
                guard let id = ClaudeSessionMetadata.tag("task-id", in: chunk), let active = scan.active[id] else { continue }
                let hasStatus = ClaudeSessionMetadata.tag("status", in: chunk) != nil
                let monitorExpired = active.isMonitor && chunk.contains("[Monitor expired")
                if hasStatus || monitorExpired {
                    scan.active[id] = nil
                }
            }
            return !scan.active.isEmpty
        }

        guard !scan.active.isEmpty else { return }
        JSONLines.forEachLine(containing: stoppedTaskMarker, in: data, range, newestFirst: false) { line in
            guard let record = (try? JSONSerialization.jsonObject(with: data[line])) as? [String: Any],
                  record["type"] as? String == "user",
                  let result = record["toolUseResult"] as? [String: Any],
                  let id = result["task_id"] as? String else { return true }
            scan.active[id] = nil
            return !scan.active.isEmpty
        }
    }

    private static func toolResultText(in block: [String: Any]) -> String {
        if let string = block["content"] as? String { return string }
        if let parts = block["content"] as? [[String: Any]] {
            return parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
        return ""
    }

    private static func extractOutputPath(from text: String) -> String? {
        let marker = "Output is being written to: "
        guard let start = text.range(of: marker)?.upperBound else { return nil }
        let rest = text[start...]
        let end = rest.firstIndex { $0 == "\n" || $0 == "\r" || $0 == " " } ?? rest.endIndex
        var path = String(rest[..<end])
        while path.hasSuffix(".") || path.hasSuffix(",") { path.removeLast() }
        return path.isEmpty ? nil : path
    }

    /// The lines in `range`, newest first, read lazily so a search can stop early. `range` starts a line.
    private static func linesNewestFirst(in data: Data, _ range: Range<Int>) -> some Sequence<Data> {
        sequence(state: range.upperBound) { end -> Data? in
            guard end > range.lowerBound else { return nil }
            let start = data[range.lowerBound..<end].lastIndex(of: 10).map { $0 + 1 } ?? range.lowerBound
            defer { end = start - 1 }
            return data[start..<end]
        }
    }

    /// The `key` value of the first or last record of `type` among the lines in `range`.
    /// `range` starts a line. Lines are only parsed when they contain the record's type.
    private static func record(ofType type: String, key: String, in data: Data, _ range: Range<Int>, last: Bool) -> String? {
        var found: String?
        JSONLines.forEachLine(containing: #""type":"\#(type)""#, in: data, range, newestFirst: last) { line in
            guard let record = (try? JSONSerialization.jsonObject(with: data[line])) as? [String: Any],
                  record["type"] as? String == type,
                  let value = (record[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else { return true }
            found = value
            return false
        }
        return found
    }

    /// Turns an agent name, kebab-case or spaced, into sentence case when no readable title was recorded.
    private static func humanized(_ agentName: String) -> String {
        let words = agentName.replacing("-", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    private func thread(_ file: File, metadata: ClaudeSessionMetadata) -> AgentThread {
        AgentThread(sessionID: file.sessionID, provider: .claude, title: metadata.title, directory: metadata.directory,
                    updatedAt: metadata.lastActivity ?? file.stamp.modified, status: .unknown, isMainTask: true, hasProviderTitle: metadata.hasProviderTitle, projectDirectory: metadata.projectDirectory,
                    model: metadata.model, reasoningEffort: metadata.reasoningEffort, isFastMode: metadata.isFastMode,
                    permissionMode: metadata.permissionMode,
                    contextUsage: metadata.contextTokens.map { AgentContextUsage(tokens: $0) },
                    edits: metadata.edits, currentDirectory: metadata.currentDirectory)
    }
}

/// What a transcript record says of its place in the parent chain. Decoding
/// only these keys skips over the request and tool output most records
/// carry, which is most of a transcript, without building objects for them.
private nonisolated struct ChainLink: Decodable {
    let type: String?
    let id: String?
    /// Whether the record has a parent at all; the first record's is null.
    let hasParent: Bool
    let parentID: String?
    let isSidechain: Bool
    let hasLeaf: Bool
    let leafID: String?
    let isCompaction: Bool
    /// The record a compaction follows in the chain it ends.
    let logicalParentID: String?

    private enum CodingKeys: String, CodingKey {
        case type, subtype, uuid, parentUuid, isSidechain, leafUuid, logicalParentUuid
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try? container.decodeIfPresent(String.self, forKey: .type)
        id = try? container.decodeIfPresent(String.self, forKey: .uuid)
        hasParent = container.contains(.parentUuid)
        parentID = try? container.decodeIfPresent(String.self, forKey: .parentUuid)
        isSidechain = (try? container.decodeIfPresent(Bool.self, forKey: .isSidechain)) == true
        hasLeaf = container.contains(.leafUuid)
        leafID = try? container.decodeIfPresent(String.self, forKey: .leafUuid)
        isCompaction = (try? container.decodeIfPresent(String.self, forKey: .subtype)) == "compact_boundary"
        logicalParentID = try? container.decodeIfPresent(String.self, forKey: .logicalParentUuid)
    }
}

/// A transcript's conversation before one of its prompts.
private nonisolated struct SettledHistory {
    let promptID: String
    let messages: [TranscriptMessage]
}
