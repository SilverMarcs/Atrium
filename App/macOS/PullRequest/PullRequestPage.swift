import SwiftUI

/// One of the chat's pull requests, in the Pull Requests tab: its header
/// with its actions, then its overview (how it stands and its description),
/// its files' diffs (shown first), its commits or its comments.
struct PullRequestPage: View {
    let pullRequest: PullRequest
    /// What the page reads from GitHub and changes there.
    @Bindable var model: PullRequestPageModel
    let project: Project?
    @State private var confirming: PullRequestConfirmation?
    /// Whether the files are wide enough for diffs side by side.
    @State private var fitsSideBySide = false
    @AppStorage(DiffLayout.key) private var preferredLayout = DiffLayout.standard

    /// Reads it again when the chat's badge for it changes, or a refresh is asked for.
    private struct LoadKey: Hashable {
        var pullRequest: PullRequest
        var refreshes: Int
    }

    private var details: PullRequestDetails? { model.details }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                header
                Picker("Show", selection: $model.segment) {
                    ForEach(PullRequestPageModel.Segment.allCases, id: \.self) { segment in
                        Text(segment.title)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .frame(maxWidth: .infinity)
            }
            .padding(16)
            Divider()
            Group {
                switch model.segment {
                case .overview: PullRequestOverview(pullRequest: pullRequest, model: model) {}
                case .files: files
                case .commits: PullRequestCommitsList(pullRequest: pullRequest, model: model)
                case .comments: PullRequestCommentsList(pullRequest: pullRequest, model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: LoadKey(pullRequest: pullRequest, refreshes: model.refreshes)) {
            await model.load()
        }
        .confirmationDialog(confirming?.title(for: pullRequest) ?? "", isPresented: $confirming.isPresent(), presenting: confirming) { confirmation in
            switch confirmation {
            case .merge(let method):
                Button(method.title) { model.start(.merge(method, deleteBranch: model.deletesBranch)) }
            case .close:
                Button("Close Pull Request", role: .destructive) { model.start(.close) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { confirmation in
            Text(confirmation.message(for: pullRequest, deletesBranch: model.deletesBranch))
        }
        .alert("Couldn’t Update \(pullRequest.numberText)", isPresented: $model.actionError.isPresent()) {
            Button("OK") {}
        } message: {
            Text(model.actionError ?? "")
        }
    }

    // MARK: - Header

    /// Its state, number and title, then its actions, all in one row when
    /// the whole title fits there, otherwise the title on its own lines.
    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                stateLabel
                title
                    .lineLimit(1)
                Spacer(minLength: 8)
                actions
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    stateLabel
                    Spacer(minLength: 8)
                    actions
                }
                .padding(.bottom, 4)
                title
                    .lineLimit(3)
            }
        }
    }

    private var stateLabel: some View {
        Label {
            Text(pullRequest.stateName)
        } icon: {
            Image(pullRequest.icon)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(pullRequest.tint)
        .fixedSize()
    }

    private var title: some View {
        Text(pullRequest.numberText + " " + pullRequest.title)
            .font(.title3.weight(.semibold))
            .textSelection(.enabled)
    }

    @ViewBuilder
    private var actions: some View {
        // Its room is always kept, so its showing doesn't change which header fits.
        ZStack {
            if model.isUpdating {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .frame(width: 16)
        primaryAction
            .disabled(model.isUpdating)
    }

    /// What comes next for it: marking a draft ready, merging it while it's
    /// open, or reopening it once it's closed.
    @ViewBuilder
    private var primaryAction: some View {
        switch pullRequest.state {
        case .draft:
            if details?.actions.contains("ready") == true {
                splitButton("Ready for Review") { model.start(.markReady) } menu: { otherActions }
            } else {
                Menu("More") { otherActions }
            }
        case .open:
            let methods = details?.mergeMethods ?? []
            if let primary = methods.first {
                splitButton(primary.title) { confirming = .merge(primary) } menu: {
                    ForEach(methods, id: \.self) { method in
                        Button(method.title) { confirming = .merge(method) }
                    }
                    if details?.canDeleteBranch == true {
                        Toggle("Delete Branch After Merging", isOn: $model.deletesBranch)
                    }
                    Divider()
                    otherActions
                }
            } else {
                Menu("More") { otherActions }
            }
        case .closed:
            if details?.actions.contains("reopen") == true {
                splitButton("Reopen") { model.start(.reopen) } menu: { otherActions }
            }
        case .merged:
            EmptyView()
        }
    }

    /// One button for the next step, its arrow opening the rest, as a split button.
    private func splitButton<Items: View>(_ title: String, action: @escaping () -> Void,
                                          @ViewBuilder menu: () -> Items) -> some View {
        Menu {
            menu()
                // Mac menus leave out item icons unless asked for.
                .labelStyle(.titleAndIcon)
        } label: {
            Text(title)
        } primaryAction: {
            action()
        }
        .menuStyle(.button)
        .buttonStyle(.borderedProminent)
        .fixedSize()
    }

    /// What else can be done with it, under the primary action's arrow.
    @ViewBuilder
    private var otherActions: some View {
        if details?.actions.contains("draft") == true {
            Button("Convert to Draft", systemImage: "pencil") { model.start(.convertToDraft) }
        }
        if details?.actions.contains("close") == true {
            Button("Close Pull Request…", systemImage: "xmark.circle") { confirming = .close }
        }
        Button("Copy Link", systemImage: "link") { Pasteboard.copy(pullRequest.url.absoluteString) }
    }

    // MARK: - Files

    @ViewBuilder
    private var files: some View {
        if let stage = model.stage, let project {
            if model.files.isEmpty {
                ContentUnavailableView("No Changes", systemImage: "doc.richtext")
            } else {
                List {
                    FileDiffSections(
                        project: project,
                        files: model.files.map { FileDiffItem($0, in: model.url, stage: stage) },
                        model: model.diffs,
                        layout: preferredLayout.fitting(sideBySide: fitsSideBySide)
                    )
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                // Just whether it fits, so resizing doesn't redraw every file.
                .onGeometryChange(for: Bool.self) { $0.size.width >= DiffLayout.sideBySideWidth } action: { fitsSideBySide = $0 }
            }
        } else if let error = model.filesError {
            ContentUnavailableView("Files Unavailable", systemImage: "doc.questionmark", description: Text(error))
        } else if model.stage != nil {
            ContentUnavailableView("Project Unavailable", systemImage: "folder.badge.questionmark")
        } else {
            ProgressView()
        }
    }
}
