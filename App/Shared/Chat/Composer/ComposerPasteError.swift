import Foundation

nonisolated enum ComposerPasteError: LocalizedError {
    case unreadableImage
    case unreadableItem
    case textFileTooLarge
    case imageLimit(Int)
    case fileCountLimit(Int)
    case fileLimit
    case folder(String)
    case fileDuringEdit

    var errorDescription: String? {
        switch self {
        case .unreadableImage: "This image could not be read."
        case .unreadableItem: "This attachment could not be read."
        case .textFileTooLarge: "Text files must be 10 MB or smaller."
        case .imageLimit(let limit): "Attach up to \(limit) images at a time."
        case .fileCountLimit(let limit): "Attach up to \(limit) files at a time."
        case .fileLimit: "Files attached to a message must be \(HostProtocol.maxPromptFileBytes / 1024 / 1024) MB or smaller together."
        case .folder(let name): "“\(name)” is a folder. Compress it to attach it as an archive."
        case .fileDuringEdit: "Files can’t be added while editing a sent message."
        }
    }
}
