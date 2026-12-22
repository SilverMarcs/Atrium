import SwiftUI

/// One repository's history and review against the branch it left, then
/// its unpushed commits, each opening its files, and its staged and
/// working changes.
struct SourceControlChangesList: View {
    let source: SourceControl
    /// The repository shown, nil for a plain folder.
    let status: GitRepositoryStatus?
    let onCommit: () -> Void
    @State private var isUnpushedExpanded = true
    @State private var isStagedExpanded = true
    @State private var isChangesExpanded = true

    var body: some View {
        List {
            if let status {
                Section {
                    NavigationLink(value: Route.commitLog(source.workspace, repository: status.repositoryRootURL)) {
                        Label("History", systemImage: "clock.arrow.circlepath")
                    }
                    NavigationLink(value: Route.review(source.workspace, repository: status.repositoryRootURL)) {
                        Label("Review Changes", systemImage: "arrow.triangle.pull")
                    }
                } footer: {
                    if !status.isUnsettled {
                        Text("No changes. The working tree is clean.")
                    }
                }
            }

            if let status, !status.unpushedCommits.isEmpty {
                Section {
                    if isUnpushedExpanded {
                        ForEach(status.unpushedCommits) { commit in
                            NavigationLink(value: Route.commit(source.workspace, repository: status.repositoryRootURL, hash: commit.hash, subject: commit.message)) {
                                Label {
                                    Text(commit.message)
                                        .lineLimit(1)
                                } icon: {
                                    Image(systemName: "circle.fill")
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                        if status.unpushedCommits.count > 1 {
                            // Against the remote branch it tracks, or the branch it left when none.
                            NavigationLink(value: Route.review(source.workspace, repository: status.repositoryRootURL, base: status.upstreamBranch)) {
                                Label("Review Together", systemImage: "square.stack")
                            }
                        }
                    }
                } header: {
                    SourceControlSectionHeader(
                        title: status.hasTrackingBranch ? "Unpushed Commits" : "Commits Not on a Remote",
                        systemImage: "arrow.up.circle",
                        isExpanded: $isUnpushedExpanded
                    ) {
                        Button("Push to Remote", systemImage: "arrow.up") { Task { await source.push(status) } }
                    }
                }
            }

            if let status, !status.stagedFiles.isEmpty {
                Section {
                    if isStagedExpanded {
                        ForEach(status.stagedFiles) { file in
                            SourceControlFileRow(source: source, status: status, file: file, isStaged: true)
                        }
                    }
                } header: {
                    SourceControlSectionHeader(title: "Staged Changes", systemImage: "checkmark.circle", isExpanded: $isStagedExpanded) {
                        Button("Commit", systemImage: "checkmark", action: onCommit)
                        Button("Unstage All", systemImage: "tray.and.arrow.up") {
                            Task { await source.unstage(status.stagedFiles, in: status) }
                        }
                    }
                }
            }

            if let status, !status.unstagedFiles.isEmpty {
                Section {
                    if isChangesExpanded {
                        ForEach(status.unstagedFiles) { file in
                            SourceControlFileRow(source: source, status: status, file: file, isStaged: false)
                        }
                    }
                } header: {
                    SourceControlSectionHeader(title: "Changes", systemImage: "circle.dashed", isExpanded: $isChangesExpanded) {
                        Button("Stage All", systemImage: "tray.and.arrow.down") {
                            Task { await source.stage(status.unstagedFiles, in: status) }
                        }
                        Button("Discard All", systemImage: "arrow.uturn.backward", role: .destructive) {
                            source.prompt = .discard(nil, status)
                        }
                    }
                }
            }
        }
        .contentMargins(.top, 10)
        .overlay {
            if source.repositories != nil {
                if status == nil {
                    ContentUnavailableView(
                        "No Repository",
                        systemImage: "arrow.triangle.branch",
                        description: Text("This folder isn’t a Git repository.")
                    )
                }
            } else {
                ProgressView()
                    .controlSize(.large)
            }
        }
    }
}
