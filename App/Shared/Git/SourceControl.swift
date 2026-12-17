import Foundation
import Observation

/// Source control for one project on its host: the repository its scope
/// shows, the Git operations run there, and what they report or need
/// confirmed. Status itself arrives from the host as it changes; an
/// operation's effect is in it by the time the operation returns.
@MainActor
@Observable
final class SourceControl {
    let host: HostClient
    let workspaceID: UUID
    let scope: ProjectScope
    private var activeTaskCount = 0
    /// Never cleared by an operation: yanking an error alert away
    /// mid-presentation crashes AppKit's sheet animation. The alert clears it
    /// when dismissed.
    var errorMessage: String?
    var successMessage: String?
    /// The confirmation an operation is waiting on.
    var prompt: SourceControlPrompt?

    init(host: HostClient, workspaceID: UUID) {
        self.host = host
        self.workspaceID = workspaceID
        scope = host.scope(for: workspaceID)
    }

    var workspace: WorkspaceRef { WorkspaceRef(hostID: host.id, workspaceID: workspaceID) }
    /// Nil until the host has sent the project's status.
    var repositories: [GitRepositoryStatus]? { scope.repositories }
    var isBusy: Bool { activeTaskCount > 0 }

    // MARK: - Changes

    var commitMessages: [URL: String] = [:]

    /// Freeze the selected paths, including both sides of any renames.
    func commit(message: String, files: [GitChangedFile], in status: GitRepositoryStatus) async throws -> Bool {
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let branch = status.branchName, !message.isEmpty, !files.isEmpty else { return false }
        let paths = files.flatMap { file in
            if file.kind == .renamed, let previous = file.previousPath {
                return [file.repositoryRelativePath, previous]
            }
            return [file.repositoryRelativePath]
        }
        try await withBusyState {
            _ = try await git(.commit(message: message, branch: branch, paths: paths), in: status.repositoryRootURL)
            successMessage = "Committed successfully"
        }
        return true
    }

    func initializeRepository(in folder: URL) async {
        await perform(.initialize, in: folder, success: "Repository initialized")
    }

    // MARK: - Remote

    func refresh(_ snapshot: GitRepositoryStatus) async {
        await perform(.refreshStatus(localOnly: false), in: snapshot)
    }

    func push(_ snapshot: GitRepositoryStatus) async {
        if snapshot.hasTrackingBranch {
            await publish(snapshot)
        } else {
            prompt = .publish(snapshot)
        }
    }

    func pull(_ snapshot: GitRepositoryStatus) async {
        await perform(.pull, in: snapshot, success: "Pulled successfully")
    }

    func commitLog(at repository: URL) async throws -> [GitLogEntry] {
        guard case .log(let entries) = try await git(.log, in: repository) else { throw HostClientError.unexpectedReply }
        return entries
    }

    // MARK: - Branches

    func selectWorktree(_ worktree: GitWorktreeInfo, in snapshot: GitRepositoryStatus) {
        scope.showWorktree(worktree.isMain ? nil : worktree.path, of: snapshot.mainRepositoryURL)
    }

    /// Open an existing worktree if possible. Otherwise switch the main checkout.
    func selectBranch(_ branch: String, in snapshot: GitRepositoryStatus) async {
        guard !branch.isEmpty, branch != snapshot.branchName else { return }
        if let worktree = snapshot.worktrees.first(where: { $0.branch == branch }) {
            selectWorktree(worktree, in: snapshot)
            return
        }
        let main = snapshot.mainRepositoryURL
        if await perform(.switchBranch(branch), in: main, success: "Switched to \(branch)") {
            scope.showWorktree(nil, of: main)
        }
    }

    func createBranch(named name: String, in snapshot: GitRepositoryStatus) async {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        await perform(.createBranch(name), in: snapshot, success: "Created branch \(name)")
    }

    func confirm(_ prompt: SourceControlPrompt) async {
        switch prompt {
        case .publish(let snapshot):
            await publish(snapshot)
        case .removeWorktree(let worktree, let snapshot):
            guard worktree.deletionUnavailableReason == nil else { return }
            await perform(.deleteWorktree(worktree.path), in: snapshot, success: "Removed worktree \(worktree.displayName)")
        }
    }

    // MARK: - Running operations

    /// Runs an operation without reporting its failure, for callers with
    /// their own error handling.
    func git(_ operation: GitOperation, in repository: URL) async throws -> GitReply {
        try await host.git(operation, in: repository, workspace: workspaceID)
    }

    /// Shares the busy indicator without sharing an operation's error state.
    func withBusyState(_ operation: () async throws -> Void) async rethrows {
        activeTaskCount += 1
        defer { activeTaskCount -= 1 }
        try await operation()
    }

    /// Pushes, publishing the branch when it has no upstream yet.
    private func publish(_ snapshot: GitRepositoryStatus) async {
        guard let branch = snapshot.branchName else {
            errorMessage = "Check out a branch before pushing."
            return
        }
        await perform(.push(branch: branch), in: snapshot, success: "Pushed successfully")
    }

    @discardableResult
    private func perform(_ operation: GitOperation, in snapshot: GitRepositoryStatus, success: String? = nil) async -> Bool {
        await perform(operation, in: snapshot.repositoryRootURL, success: success)
    }

    @discardableResult
    private func perform(_ operation: GitOperation, in repository: URL, success: String? = nil) async -> Bool {
        successMessage = nil
        guard await run(operation, in: repository) != nil else { return false }
        if let success { successMessage = success }
        return true
    }

    private func run(_ operation: GitOperation, in repository: URL) async -> GitReply? {
        activeTaskCount += 1
        defer { activeTaskCount -= 1 }
        do {
            return try await git(operation, in: repository)
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }
}

extension GitRepositoryStatus {
    /// A checked-out branch appears once, under its worktree. The main checkout
    /// appears under its branch unless detached.
    var selectableWorktrees: [GitWorktreeInfo] {
        worktrees.filter { !$0.isMain || $0.branch == nil }
    }

    var selectableBranches: [String] {
        let checkedOut = Set(selectableWorktrees.compactMap(\.branch))
        return localBranches.filter { !checkedOut.contains($0) }
    }
}
