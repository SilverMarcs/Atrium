import AppKit
import Observation

/// `~/.agents` and the links to it, as the host reads and changes them for Settings.
@MainActor
@Observable
final class GlobalAgentsStore {
    struct LinkConflict: Identifiable, Equatable {
        let id = UUID()
        let link: AgentFiles.Link
    }

    /// Providers installed on this Mac; only these get link rows, counts and bulk links.
    var installedProviders: [AgentProvider] = []
    /// The files as last read; nil until the host has.
    private(set) var files: AgentFiles?
    /// Why the host couldn't read them, such as one that's too old to.
    private(set) var readError: String?
    var pendingConflict: LinkConflict?
    var actionError: String?

    @ObservationIgnored private let mac: MacHost
    /// The last request, which the next one waits for.
    @ObservationIgnored private var last: Task<Void, Never>?

    init(mac: MacHost) {
        self.mac = mac
    }

    var instructions: String { files?.instructions?.text ?? "" }
    var skills: [AgentFiles.Skill] { files?.skills ?? [] }

    var instructionsLineCount: Int {
        instructions.isEmpty ? 0 : instructions.split(separator: "\n", omittingEmptySubsequences: false).count
    }

    // MARK: - Links

    private var installedLinks: [AgentFiles.Link] { installedProviders.flatMap(links) }

    func links(of provider: AgentProvider) -> [AgentFiles.Link] {
        files?.links.filter { $0.target.provider == provider } ?? []
    }

    var unlinkedTargetCount: Int { installedLinks.count { !$0.status.isReady } }

    func unlinkedCount(for provider: AgentProvider) -> Int {
        installedProviders.contains(provider) ? links(of: provider).count { !$0.status.isReady } : 0
    }

    var hasQuickLinkableTargets: Bool { installedLinks.contains(where: \.status.isSafeToLink) }

    /// Links a provider, once the user has said what to do with anything in the way.
    func requestLink(_ link: AgentFiles.Link) {
        if link.status.isSafeToLink {
            change(.link([link.target]))
        } else if !link.status.isReady {
            pendingConflict = LinkConflict(link: link)
        }
    }

    func linkAllSafe() {
        change(.link(installedLinks.filter(\.status.isSafeToLink).map(\.target)))
    }

    func resolveConflict(_ conflict: LinkConflict, strategy: AgentFilesRequest.ConflictStrategy) {
        pendingConflict = nil
        change(.replace(conflict.link.target, strategy))
    }

    func unlink(_ link: AgentFiles.Link) {
        change(.unlink(link.target))
    }

    // MARK: - Requests

    func refresh() {
        Task { readError = await perform(.read) }
    }

    private func change(_ request: AgentFilesRequest) {
        Task { await make(request) }
    }

    /// Changes something, and says whether it worked.
    @discardableResult
    func make(_ request: AgentFilesRequest) async -> Bool {
        guard let error = await perform(request) else { return true }
        actionError = error
        // Part of it may have happened.
        refresh()
        return false
    }

    /// Takes on the files as they are after a request, or says what went wrong.
    private func perform(_ request: AgentFilesRequest) async -> String? {
        let previous = last
        let task = Task { () -> String? in
            await previous?.value
            do {
                guard case .agentFiles(let files) = try await mac.perform(.agentFiles(request)) else {
                    throw HostClientError.unexpectedReply
                }
                if files != self.files { self.files = files }
                return nil
            } catch {
                return error.localizedDescription
            }
        }
        last = Task { _ = await task.value }
        return await task.value
    }

    // MARK: - Finder

    /// Shows a file or folder in Finder, or the closest folder that's there.
    func revealInFinder(_ url: URL) {
        var url = url
        while !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)), url.pathComponents.count > 1 {
            url.deleteLastPathComponent()
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func copySymlinkCommand(for link: AgentFiles.Link) {
        Pasteboard.copy(link.symlinkCommand)
    }
}
