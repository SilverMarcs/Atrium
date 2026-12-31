import Foundation
import UniformTypeIdentifiers

/// A file attached to a prompt draft other than as an image, such as a PDF
/// or an archive. It goes to the host as it is, uploaded when the prompt is
/// sent, and the prompt references where the host saved it.
nonisolated struct ComposerFile: Identifiable, Sendable {
    enum Content: Sendable {
        case data(Data)
        /// Already on the host, as in a prompt taken back from its queue.
        case saved(path: String)
    }

    let id = UUID()
    let name: String
    let content: Content

    /// The bytes to upload; a file already on the host has none.
    var byteCount: Int {
        if case .data(let data) = content { data.count } else { 0 }
    }

    /// The file to upload, unless it's on the host already.
    var upload: PromptFile? {
        if case .data(let data) = content { PromptFile(name: name, data: data) } else { nil }
    }

    /// Where the host has the file, once it's there.
    var savedPath: String? {
        if case .saved(let path) = content { path } else { nil }
    }

    init(name: String, content: Content) {
        self.name = name
        self.content = content
    }

    /// Reads a picked, dropped or pasted file while keeping security-scoped
    /// access, refusing folders and anything too large to send.
    init(contentsOf url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        if values.isDirectory == true { throw ComposerPasteError.folder(url.lastPathComponent) }
        guard (values.fileSize ?? 0) <= HostProtocol.maxPromptFileBytes else {
            throw ComposerPasteError.fileLimit
        }
        self.init(name: url.lastPathComponent, content: .data(try Data(contentsOf: url)))
    }

    /// The files a prompt references, already on the host.
    static func saved(_ paths: [String]) -> [ComposerFile] {
        paths.map { ComposerFile(name: URL(fileURLWithPath: $0).lastPathComponent, content: .saved(path: $0)) }
    }

    /// A symbol for a file by its name's extension.
    static func symbolName(for name: String) -> String {
        guard let type = UTType(filenameExtension: (name as NSString).pathExtension) else { return "doc" }
        if type.conforms(to: .pdf) { return "doc.richtext" }
        if type.conforms(to: .archive) { return "doc.zipper" }
        if type.conforms(to: .image) { return "photo" }
        if type.conforms(to: .audiovisualContent) { return "film" }
        if type.conforms(to: .text) { return "doc.text" }
        return "doc"
    }
}
