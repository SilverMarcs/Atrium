import SwiftUI

/// Branch switching and worktree management for the current repository.
struct GitBranchListSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var source: SourceControl
    private let snapshot: GitRepositoryStatus

    init(snapshot: GitRepositoryStatus, state: GitInspectorState) {
        self.snapshot = snapshot
        _source = State(initialValue: SourceControl(host: state.model.host, workspaceID: state.model.workspaceID))
    }

    private var status: GitRepositoryStatus {
        source.repositories?.first { $0.repositoryRootURL == snapshot.repositoryRootURL } ?? snapshot
    }

    var body: some View {
        let worktrees = status.selectableWorktrees
        let branches = status.selectableBranches
        NavigationStack {
            List {
                if !branches.isEmpty {
                    Section("Local") {
                        ForEach(branches, id: \.self) { branch in
                            Button {
                                Task {
                                    await source.selectBranch(branch, in: status)
                                    if source.errorMessage == nil { dismiss() }
                                }
                            } label: {
                                GitBranchRow(name: branch, icon: "arrow.triangle.branch", isCurrent: status.branchName == branch)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if !worktrees.isEmpty {
                    Section("Worktrees") {
                        ForEach(worktrees, id: \.path) { worktree in
                            HStack {
                                Button {
                                    source.selectWorktree(worktree, in: status)
                                    dismiss()
                                } label: {
                                    GitBranchRow(
                                        name: worktree.branch ?? worktree.displayName,
                                        subtitle: worktree.path.path(percentEncoded: false),
                                        icon: "folder",
                                        isCurrent: worktree.isCurrent
                                    )
                                }
                                .buttonStyle(.plain)
                                if worktree.deletionUnavailableReason == nil {
                                    Button("Remove Worktree…", systemImage: "trash", role: .destructive) {
                                        source.prompt = .removeWorktree(worktree, status)
                                    }
                                    .buttonStyle(.borderless)
                                    .labelStyle(.iconOnly)
                                    .help("Remove Worktree…")
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.inset)
            .disabled(source.isBusy)
            .overlay {
                if branches.isEmpty && worktrees.isEmpty {
                    ContentUnavailableView("No Branches", systemImage: "arrow.triangle.branch")
                }
            }
            .navigationTitle("Branches")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .frame(width: 420, height: 440)
        .sourceControlAlerts(source)
    }
}
