import Foundation

/// Loads one file's diff from the project's host: its hunks, or the image
/// before and after for an image.
@Observable
@MainActor
final class DiffLoadModel {
    enum Phase {
        case loading
        /// The file's hunks, nil when it has none.
        case text(DiffFilePresentation?)
        case image(old: Data?, new: Data?)
        case message(String)
    }

    private(set) var phase: Phase = .loading

    /// Reads the diff, keeping the last one in `phase` until the new one
    /// lands, so a refresh doesn't empty the screen.
    func load(_ reference: GitDiffReference, from source: SourceControl) async {
        phase = await Self.phase(of: reference, from: source)
    }

    private static func phase(of reference: GitDiffReference, from source: SourceControl) async -> Phase {
        do {
            if FileTypes.isImage(reference.fileURL.path) {
                guard case .images(let old, let new) = try await source.git(.imageDiff(reference), in: reference.repositoryRootURL) else {
                    throw HostClientError.unexpectedReply
                }
                return .image(old: old, new: new)
            }
            guard case .diff(let hunks) = try await source.git(.diff(reference), in: reference.repositoryRootURL) else {
                throw HostClientError.unexpectedReply
            }
            return .text(hunks.isEmpty ? nil : DiffFilePresentation(raw: hunks))
        } catch {
            return .message("Failed to load diff: \(error.localizedDescription)")
        }
    }
}
