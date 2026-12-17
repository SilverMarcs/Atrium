import Foundation

/// Loads T3's patch for a single file.
@Observable
@MainActor
final class DiffLoadModel {
    enum Phase {
        case loading
        /// The file's hunks, nil when it has none; why the diff is too big
        /// to draw unasked, and whether its lines are short enough to
        /// highlight, as `LargeDiff` says.
        case text(DiffFilePresentation?, foldReason: String?, highlights: Bool)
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
            guard case .diff(let presentation) = try await source.git(.diff(reference), in: reference.repositoryRootURL) else {
                throw HostClientError.unexpectedReply
            }
            guard !presentation.hunks.isEmpty else { return .text(nil, foldReason: nil, highlights: true) }
            let counts = presentation.counts
            return .text(
                presentation,
                foldReason: LargeDiff.foldReason(changedLines: counts.added + counts.removed, bytes: presentation.byteCount),
                highlights: presentation.hunks.allSatisfy { hunk in
                    hunk.lines.allSatisfy { LargeDiff.canHighlight($0.content) }
                }
            )
        } catch {
            return .message("Failed to load diff: \(error.localizedDescription)")
        }
    }
}
