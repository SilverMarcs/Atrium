import SwiftUI

struct SourceControlChangesList: View {
    let source: SourceControl
    /// The repository shown, nil for a plain folder.
    let status: GitRepositoryStatus?
    let onCommit: () -> Void
    @State private var isChangesExpanded = true

    var body: some View {
        List {
            if let status {
                Section {
                    NavigationLink(value: Route.commitLog(source.workspace, repository: status.repositoryRootURL)) {
                        Label("Branch Commits", systemImage: "clock.arrow.circlepath")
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

            if let status, !status.files.isEmpty {
                Section {
                    if isChangesExpanded {
                        ForEach(status.files) { file in
                            NavigationLink(value: Route.fileDiff(source.workspace, file: file, repository: status.repositoryRootURL, stage: .workingTree)) {
                                ChangedFileLabel(file: file)
                            }
                        }
                    }
                } header: {
                    SourceControlSectionHeader(title: "Changes (\(status.files.count))", systemImage: "circle.dashed", isExpanded: $isChangesExpanded) {
                        Button("Commit…", systemImage: "checkmark", action: onCommit)
                            .disabled(source.isBusy || !status.canCommit)
                    }
                }
            }
        }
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
