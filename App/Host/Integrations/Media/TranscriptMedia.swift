import CryptoKit
import Foundation

/// Only explicitly observed references can be served. Store the small
/// per-task allowlist separately so a cold media miss never reads history.
@MainActor
final class TranscriptMedia {
    private struct Scope: Codable {
        let directory: String
        var images: Set<String> = []
        var pages: [String: PageImageScope] = [:]
    }
    private let dimensions = MediaDimensions()
    private var scopes: [String: Scope] = [:]
    private let folder = HostStorage.directory.appending(path: "TranscriptMedia", directoryHint: .isDirectory)

    private func file(_ id: String) -> URL {
        folder.appending(path: SHA256.hash(data: Data(id.utf8)).hexPrefix(32) + ".plist")
    }

    func restore(_ thread: AgentThread) {
        if scopes[thread.id]?.directory == thread.directory { return }
        if scopes.count >= 32, let evicted = scopes.keys.first { scopes[evicted] = nil }
        if let data = try? Data(contentsOf: file(thread.id)),
           let scope = try? PropertyListDecoder().decode(Scope.self, from: data), scope.directory == thread.directory {
            scopes[thread.id] = scope
        } else {
            scopes[thread.id] = Scope(directory: thread.directory)
        }
    }

    /// The absolute path a source names: `~/` is the home folder, and a relative
    /// path starts at the task's directory. `..` and `.` are resolved, so a path
    /// written two ways matches.
    nonisolated static func resolve(_ path: String, in directory: String) -> String {
        let url = if path.hasPrefix("/") {
            URL(filePath: path, directoryHint: .notDirectory)
        } else if path == "~" || path.hasPrefix("~/") {
            FileManager.default.homeDirectoryForCurrentUser.appending(path: String(path.dropFirst(2)), directoryHint: .notDirectory)
        } else {
            URL(filePath: directory, directoryHint: .isDirectory).appending(path: path, directoryHint: .notDirectory)
        }
        return url.standardizedFileURL.path(percentEncoded: false)
    }

    /// The host paths of the images in an HTML page, resolved against `directory`.
    nonisolated static func imagePaths(inPage html: String, directory: String) -> [String] {
        hostPaths(MediaSource.htmlImages(in: html), directory: directory)
    }

    /// Resolve each reference while registering it for the page. The original
    /// text, including captions and non-size Markdown titles, stays untouched.
    func prepare(_ messages: [TranscriptMessage], of thread: AgentThread) async -> [TranscriptMessage] {
        restore(thread)
        guard var scope = scopes[thread.id] else { return messages }
        var references: [Int: [String: String]] = [:]
        let count = scope.images.count + scope.pages.count
        for (index, message) in messages.enumerated() {
            for block in message.blocks {
                switch block {
                case .text(let text, _, _):
                    guard text.contains("![") else { continue }
                    for (source, size) in MediaSource.markdownImages(in: text) {
                        guard case .host(let path)? = MediaSource(source) else { continue }
                        let file = Self.resolve(path, in: thread.directory)
                        scope.images.insert(file)
                        if message.role == .assistant, size == nil, !MediaSource.isPDF(file), MediaPlayback(path: file) != .audio {
                            references[index, default: [:]][path] = file
                        }
                    }
                case .page(let page, _):
                    // A key names the page's content, so its images are read once.
                    guard let key = page.key, scope.pages[key] == nil, let html = ChatPages.html(forKey: key) else { continue }
                    let images = Self.imagePaths(inPage: html, directory: thread.directory)
                    scope.images.formUnion(images)
                    scope.pages[key] = PageImageScope(html: html, directory: thread.directory, imagePaths: images)
                case .tools, .report, .event:
                    continue
                }
            }
        }
        if count != scope.images.count + scope.pages.count {
            scopes[thread.id] = scope
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? PropertyListEncoder().encode(scope).write(to: file(thread.id), options: .atomic)
        }
        guard !references.isEmpty else { return messages }
        let sizes = await dimensions.read(Set(references.values.flatMap(\.values)))
        var result = messages
        for (index, paths) in references {
            let known = paths.compactMapValues { sizes[$0] }
            if !known.isEmpty { result[index].mediaSizes = known }
        }
        return result
    }

    func shows(page key: String, in taskID: String) -> Bool {
        scopes[taskID]?.pages[key] != nil
    }

    /// Whether the task showed the image, by its resolved path.
    func shows(image path: String, in taskID: String) -> Bool {
        scopes[taskID]?.images.contains(path) == true
    }

    func shows(image canonicalPath: String, onPage key: String, in taskID: String) -> Bool {
        scopes[taskID]?.pages[key]?.allows(canonicalPath: canonicalPath) == true
    }

    func forget(_ taskID: String) {
        scopes[taskID] = nil
        try? FileManager.default.removeItem(at: file(taskID))
    }

    private nonisolated static func hostPaths(_ sources: [String], directory: String) -> [String] {
        sources.compactMap { source in
            guard case .host(let path)? = MediaSource(source) else { return nil }
            return resolve(path, in: directory)
        }
    }
}

/// File metadata and ImageIO stay off the main actor. No media downloads or
/// poster decoding are needed to lay out a transcript.
private actor MediaDimensions {
    private struct Entry {
        let modified: Date
        let bytes: Int
        let size: CGSize?
    }
    private var cache: [String: Entry] = [:]

    func read(_ paths: Set<String>) async -> [String: CGSize] {
        var sizes: [String: CGSize] = [:]
        for path in paths {
            if Task.isCancelled { break }
            let url = URL(filePath: path)
            guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  info.isRegularFile == true, let bytes = info.fileSize, let modified = info.contentModificationDate else { continue }
            if let cached = cache[path], cached.modified == modified, cached.bytes == bytes {
                sizes[path] = cached.size
                continue
            }
            let size = MediaPlayback(path: path) == .video
                ? await TranscriptImage.size(ofVideoAt: url)
                : TranscriptImage.size(ofImageAt: url)
            if cache.count >= 1024, let key = cache.keys.first { cache[key] = nil }
            cache[path] = Entry(modified: modified, bytes: bytes, size: size)
            sizes[path] = size
        }
        return sizes
    }
}
