import Foundation

/// Images and other files attached to prompts from clients, written to files
/// the agent can read. They're kept with the other media chats show, for a week.
nonisolated enum PromptAttachments {
    private static let directory = HostStorage.media
    /// Each file in a folder of its own, under the name it was sent with.
    static let filesDirectory = directory.appending(path: PromptReference.filesFolder, directoryHint: .isDirectory)
    /// Where images were saved before, which older chats still refer to.
    private static let folders = [directory, URL.temporaryDirectory.appending(path: "PromptAttachments", directoryHint: .isDirectory)]
        .map { $0.standardizedFileURL.resolvingSymlinksInPath() }

    /// Only the leading references Diffs adds, never paths in the user's prose
    /// or references to files elsewhere in their project. Recognition does not
    /// depend on the file still existing.
    static func references(in text: String) -> (text: String, files: [URL]) {
        var remainder = text[...]
        var files: [URL] = []
        while let line = remainder.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first,
              let path = PromptReference.path(in: line) {
            let url = URL(fileURLWithPath: path)
            guard path.hasPrefix("/"), url.pathExtension == "jpg",
                  UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
                  folders.contains(url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()) else { break }
            files.append(url)
            remainder = remainder.dropFirst(line.count)
            if remainder.first == "\n" { remainder = remainder.dropFirst() }
        }
        return (String(remainder), files)
    }

    /// Saves JPEG images and returns their files, in order.
    static func save(_ images: [Data]) throws -> [URL] {
        guard !images.isEmpty else { return [] }
        guard images.count <= HostProtocol.maxPromptImages else {
            throw IntegrationError(message: "Attach up to \(HostProtocol.maxPromptImages) images at a time.")
        }
        guard images.allSatisfy({ $0.starts(with: [0xFF, 0xD8, 0xFF]) }) else {
            throw IntegrationError(message: "Only JPEG images can be attached.")
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return try images.map { data in
            let url = directory.appending(path: "\(UUID().uuidString).jpg")
            try data.write(to: url, options: .atomic)
            return url
        }
    }

    /// Saves files other than images, each under its own name, and returns
    /// their files, in order.
    @concurrent
    static func save(_ files: [PromptFile]) async throws -> [URL] {
        guard files.count <= HostProtocol.maxPromptFiles else {
            throw IntegrationError(message: "Attach up to \(HostProtocol.maxPromptFiles) files at a time.")
        }
        guard files.reduce(0, { $0 + $1.data.count }) <= HostProtocol.maxPromptFileBytes else {
            throw IntegrationError(message: "Files attached to a message must be \(HostProtocol.maxPromptFileBytes / 1024 / 1024) MB or smaller together.")
        }
        var saved: [URL] = []
        do {
            for file in files {
                let folder = filesDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let url = folder.appending(path: fileName(file.name), directoryHint: .notDirectory)
                saved.append(url)
                try file.data.write(to: url, options: .atomic)
            }
        } catch {
            for url in saved { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            throw error
        }
        return saved
    }

    /// A name that stays one file in its folder and one line in the prompt,
    /// short enough for APFS, keeping its extension.
    static func fileName(_ name: String) -> String {
        let scalars = name.unicodeScalars.map { scalar -> Unicode.Scalar in
            scalar == "/" || scalar == ":" || CharacterSet.controlCharacters.contains(scalar)
                || CharacterSet.newlines.contains(scalar) ? "-" : scalar
        }
        let cleaned = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
        guard !cleaned.isEmpty, cleaned != ".", cleaned != ".." else { return "File" }
        let maxBytes = 200
        guard cleaned.utf8.count > maxBytes else { return cleaned }
        let pathExtension = (cleaned as NSString).pathExtension
        let suffix = pathExtension.isEmpty || pathExtension.utf8.count > 20 ? "" : "." + pathExtension
        var stem = suffix.isEmpty ? cleaned : String(cleaned.dropLast(suffix.count))
        while stem.utf8.count + suffix.utf8.count > maxBytes { stem.removeLast() }
        return stem + suffix
    }
}
