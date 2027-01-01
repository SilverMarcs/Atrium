import Foundation
import UniformTypeIdentifiers

/// Reads the share sheet's item providers into what a prompt can carry: up
/// to `HostProtocol.maxPromptImages` images, files within
/// `HostProtocol.maxPromptFiles` and `HostProtocol.maxPromptFileBytes`, and
/// links and text for the message. Anything past those limits is left out,
/// and the first reason why is kept to show.
///
/// Share extensions run under a tight memory limit, so items load one at a
/// time, images are scaled down straight from their files, and no file is
/// read into memory before its size is known.
enum SharedContentLoader {
    private enum Kind {
        case image(UTType)
        case file(UTType)
        case text
    }

    static func load(_ providers: [NSItemProvider]) async -> SharedContent {
        var content = SharedContent()
        var lines: [String] = []
        for provider in providers {
            do {
                switch kind(of: provider) {
                case .image(let type):
                    guard content.images.count < HostProtocol.maxPromptImages else {
                        throw ComposerPasteError.imageLimit(HostProtocol.maxPromptImages)
                    }
                    if let image = try await load(type, from: provider, { ComposerImage.prepare(fileAt: $0).map(SharedImage.init) }) {
                        content.images.append(image)
                    } else {
                        // One the composer can't decode, such as an SVG, goes as a file.
                        try await attachFile(type, from: provider, to: &content)
                    }
                case .file(let type):
                    try await attachFile(type, from: provider, to: &content)
                case .text:
                    if let line = await loadText(from: provider), !lines.contains(line) { lines.append(line) }
                case nil:
                    continue
                }
            } catch {
                if content.problem == nil { content.problem = error.localizedDescription }
            }
        }
        content.text = lines.joined(separator: "\n")
        return content
    }

    /// Images as images, links and text for the message, and any other
    /// file, a text file included, as a file.
    private static func kind(of provider: NSItemProvider) -> Kind? {
        let types = provider.registeredContentTypes
        if let image = types.first(where: { $0.conforms(to: .image) }) { return .image(image) }
        if let file = types.first(where: { $0.conforms(to: .data) && !$0.conforms(to: .url) && !$0.conforms(to: .text) }) {
            return .file(file)
        }
        // Text with a file name came from a file, such as source code from Files.
        if let suggestedName = provider.suggestedName, !URL(filePath: suggestedName).pathExtension.isEmpty,
           let file = types.first(where: { $0.conforms(to: .text) }) {
            return .file(file)
        }
        if provider.canLoadObject(ofClass: NSURL.self) || provider.canLoadObject(ofClass: NSString.self) { return .text }
        return nil
    }

    private static func attachFile(_ type: UTType, from provider: NSItemProvider, to content: inout SharedContent) async throws {
        guard content.files.count < HostProtocol.maxPromptFiles else {
            throw ComposerPasteError.fileCountLimit(HostProtocol.maxPromptFiles)
        }
        // Too large a file is refused before it's read.
        let file = try await load(type, from: provider) { try ComposerFile(contentsOf: $0) }
        guard content.fileBytes + file.byteCount <= HostProtocol.maxPromptFileBytes else { throw ComposerPasteError.fileLimit }
        content.files.append(file)
    }

    /// Reads the provider's own file before the provider deletes it, which
    /// it does as soon as its handler returns.
    private static func load<Value: Sendable>(
        _ type: UTType, from provider: NSItemProvider, _ read: @escaping @Sendable (URL) throws -> Value
    ) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadFileRepresentation(for: type) { @Sendable url, _, error in
                continuation.resume(with: Result {
                    guard let url else { throw error ?? ComposerPasteError.unreadableItem }
                    return try read(url)
                })
            }
        }
    }

    /// A web link or plain text. A file's link is left out.
    private static func loadText(from provider: NSItemProvider) async -> String? {
        if provider.canLoadObject(ofClass: NSURL.self) {
            return await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: NSURL.self) { @Sendable object, _ in
                    let url = object as? URL
                    continuation.resume(returning: url?.isFileURL == false ? url?.absoluteString : nil)
                }
            }
        }
        guard provider.canLoadObject(ofClass: NSString.self) else { return nil }
        let text = await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: NSString.self) { @Sendable object, _ in
                continuation.resume(returning: object as? String)
            }
        }
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}
