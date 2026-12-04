import SwiftUI

/// A review's files in the Git tab, under a header with what they're
/// compared with and their totals; picking one opens its diff.
struct GitReviewList: View {
    @Bindable var review: GitReview

    var body: some View {
        Group {
            if review.files.isEmpty && review.loadError == nil && (review.isLoading || review.stage == nil) {
                ProgressView()
            } else if let loadError = review.loadError {
                ContentUnavailableView(
                    "Unable to Load Changes",
                    systemImage: "exclamationmark.triangle",
                    description: Text(loadError)
                )
            } else if review.files.isEmpty {
                ContentUnavailableView(
                    "No Changes",
                    systemImage: "doc.richtext",
                    description: Text(review.comparison.map { "Nothing here that isn’t in \($0.base)." } ?? "Nothing to show here.")
                )
            } else {
                List(selection: $review.selectedFileID) {
                    header
                    ForEach(review.files) { compared in
                        row(compared)
                    }
                    .listRowSeparator(.hidden)
                }
                .scrollContentBackground(.hidden)
            }
        }
        // Fills the space between the bars, so the scope footer stays at
        // the bottom while the list is empty.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: InspectorSelection(review, review.selectedFileID)) { old, new in
            guard old.owner == new.owner, let id = new.selection else { return }
            review.openDiff(of: id)
        }
        .task(id: ObjectIdentifier(review)) {
            await review.load()
        }
    }

    /// What the files are, with what they add and remove in all.
    private var header: some View {
        HStack(spacing: 4) {
            Label {
                Text(title)
            } icon: {
                if let pullRequest = review.pullRequest {
                    Image(pullRequest.icon)
                        .foregroundStyle(pullRequest.tint)
                } else {
                    Image(systemName: systemImage)
                        .foregroundStyle(.accent)
                }
            }
            .font(.subheadline)
            .lineLimit(1)

            Spacer(minLength: 8)
            if review.isLoading {
                ProgressView()
                    .controlSize(.mini)
            } else if let comparison = review.comparison {
                LineCounts(added: comparison.added, removed: comparison.removed)
                    .font(.subheadline)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
        .fillsInspectorRow()
        .listRowInsets(.vertical, 0)
        .listRowSeparator(.hidden)
        .help(review.comparison.map {
            "\($0.commitCount) \($0.commitCount == 1 ? "commit" : "commits") since \($0.baseRef), compared from where they split, \($0.mergeBase.prefix(7))"
        } ?? "")
    }

    private var title: String {
        switch review.target.subject {
        case .branch:
            review.comparison.map { "Since \($0.base)" } ?? ""
        case .pullRequest:
            review.pullRequest.map { "\($0.branch) into \($0.base ?? review.comparison?.base ?? "")" } ?? ""
        case .commit(_, let message):
            message
        }
    }

    private var systemImage: String {
        if case .commit = review.target.subject { "circle.fill" } else { "arrow.triangle.branch" }
    }

    private func row(_ compared: GitComparedFile) -> some View {
        let file = compared.file
        return FileLabel(name: file.name, icon: FileIcon.image(for: file.fileURL)) {
            if let added = compared.added, let removed = compared.removed {
                LineCounts(added: added, removed: removed)
                    .font(.caption)
                    .monospacedDigit()
            }
            GitStatusBadge(kind: file.kind, staged: true)
        }
        .padding(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .help(file.repositoryRelativePath)
        .tag(compared.id)
    }
}
