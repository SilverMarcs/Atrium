import Foundation
import UniformTypeIdentifiers

/// Decodes pasted and dropped attachments for both desktop and iOS composers.
nonisolated enum ComposerPasteContent: Sendable {
    case text(String)
    case image(ComposerImage)
    /// Any other file, such as a PDF or an archive, sent as it is.
    case file(ComposerFile)

    /// Concrete image formats, most useful first. Screenshot thumbnails can
    /// advertise private formats before their usable image representation.
    static let imageTypes: [UTType] = [.png, .jpeg, .heic, .heif, .gif, .tiff, .webP, .bmp, .image]

    /// Text files go into the draft, images are attached as images, and any
    /// other file as it is.
    @concurrent
    static func load(contentsOf url: URL) async throws -> Self {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if UTType(filenameExtension: url.pathExtension)?.conforms(to: .text) == true {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= 10 * 1024 * 1024 else { throw ComposerPasteError.textFileTooLarge }
            var encoding = String.Encoding.utf8
            return .text(try String(contentsOf: url, usedEncoding: &encoding))
        }
        return try await loadAttachment(contentsOf: url)
    }

    /// Picked files are attached rather than read into the draft, text
    /// included. An image the composer can't decode, such as an SVG, goes as a file.
    @concurrent
    static func loadAttachment(contentsOf url: URL) async throws -> Self {
        if UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true,
           let image = try await ComposerImage.prepare(contentsOf: url) {
            return .image(image)
        }
        return .file(try ComposerFile(contentsOf: url))
    }

    static func load(imageData: Data) async throws -> Self {
        guard let image = await ComposerImage.prepare(imageData) else {
            throw ComposerPasteError.unreadableImage
        }
        return .image(image)
    }

    /// Returns nil for ordinary text and links so the native editor keeps its
    /// own selection, undo, and text-paste behavior.
    @MainActor
    static func load(from provider: NSItemProvider) async throws -> Self? {
        try await beginLoading(from: provider, prefersFileURL: true)?.value
    }

    /// Starts the provider request before the drop callback returns, while the
    /// system still grants access to its payload. Decoding can finish later.
    @MainActor
    static func beginLoading(from provider: NSItemProvider, prefersFileURL: Bool = false) -> Task<Self?, Error>? {
        let imageType = imageTypes.first { provider.hasItemConformingToTypeIdentifier($0.identifier) }
        let isFileURL = (prefersFileURL || imageType == nil)
            && provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        guard let type = isFileURL ? UTType.fileURL : imageType else {
            return fileType(of: provider).map { loadFile($0, from: provider) }
        }

        let transfer = loadData(type, from: provider)
        return Task {
            guard isFileURL else { return try await load(imageData: transfer.value) }
            guard let url = URL(dataRepresentation: try await transfer.value, relativeTo: nil), url.isFileURL else { return nil }
            do {
                return try await load(contentsOf: url)
            } catch {
                // The file can sit where this app may not read, such as an
                // image pasted from Spotlight's clipboard history. The item's
                // own image data still pastes.
                guard let imageType else { throw error }
                return try await load(imageData: loadData(imageType, from: provider).value)
            }
        }
    }

    /// The type of a file that comes without a URL, as from another app on
    /// iPhone and iPad. Items with text or links stay with the editor.
    @MainActor
    private static func fileType(of provider: NSItemProvider) -> UTType? {
        let types = provider.registeredContentTypes
        guard !types.contains(where: { $0.conforms(to: .text) || $0.conforms(to: .url) }) else { return nil }
        return types.first { $0.conforms(to: .data) }
    }

    /// Reads the provider's copy of the file before it's deleted.
    @MainActor
    private static func loadFile(_ type: UTType, from provider: NSItemProvider) -> Task<Self?, Error> {
        let transfer = AsyncThrowingStream<ComposerFile, Error> { continuation in
            _ = provider.loadFileRepresentation(for: type) { url, _, error in
                do {
                    guard let url else { throw error ?? ComposerPasteError.unreadableItem }
                    continuation.yield(try ComposerFile(contentsOf: url))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
        return Task {
            for try await file in transfer { return .file(file) }
            throw ComposerPasteError.unreadableItem
        }
    }

    @MainActor
    private static func loadData(_ type: UTType, from provider: NSItemProvider) -> Task<Data, Error> {
        let transfer = AsyncThrowingStream<Data, Error> { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, error in
                if let data {
                    continuation.yield(data)
                    continuation.finish()
                } else {
                    continuation.finish(throwing: error ?? ComposerPasteError.unreadableItem)
                }
            }
        }
        return Task {
            for try await data in transfer { return data }
            throw ComposerPasteError.unreadableItem
        }
    }
}
