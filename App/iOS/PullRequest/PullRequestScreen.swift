import SwiftUI

/// One of a chat's pull requests, pushed over the chat, as long as the chat
/// still has it.
struct PullRequestScreen: View {
    let host: HostClient
    let taskID: String
    let url: URL

    var body: some View {
        if let pullRequest = host.task(taskID)?.pullRequests.first(where: { $0.url == url }) {
            PullRequestPage(host: host, taskID: taskID, pullRequest: pullRequest)
        } else {
            ContentUnavailableView(
                "Pull Request Unavailable", systemImage: "arrow.triangle.pull",
                description: Text("It’s no longer linked to this chat."))
        }
    }
}

/// A pull request's page, as the Mac's: its overview (its state and title,
/// how it stands, its description and checks), its files, each opening its
/// diff, its commits or its comments; its actions in the toolbar.
private struct PullRequestPage: View {
    let host: HostClient
    let taskID: String
    let pullRequest: PullRequest
    @State private var model: PullRequestPageModel
    @State private var confirming: PullRequestConfirmation?

    init(host: HostClient, taskID: String, pullRequest: PullRequest) {
        self.host = host
        self.taskID = taskID
        self.pullRequest = pullRequest
        _model = State(initialValue: PullRequestPageModel(host: host, pullRequest: pullRequest))
    }

    /// Reads it again when the chat's badge for it changes, a refresh is
    /// asked for, or the host connects again, as after the app comes back.
    private struct LoadKey: Hashable {
        var pullRequest: PullRequest
        var refreshes: Int
        var isConnected: Bool
    }

    /// The chat's project, whose checkout of the repository its files are compared in.
    private var workspaceID: UUID? { host.task(taskID)?.workspaceID }

    var body: some View {
        Group {
            switch model.segment {
            case .overview:
                PullRequestOverview(pullRequest: pullRequest, model: model) { header }
            case .files: files
            case .commits: PullRequestCommitsList(pullRequest: pullRequest, model: model)
            case .comments: PullRequestCommentsList(pullRequest: pullRequest, model: model)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaBar(edge: .top) {
            Picker("Show", selection: $model.segment) {
                ForEach(PullRequestPageModel.Segment.allCases, id: \.self) { segment in
                    Text(segment.title)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal)
            .padding(.bottom, 8)
        }
        .refreshable { model.refresh() }
        .navigationTitle(pullRequest.numberText)
        .navigationSubtitle(pullRequest.repository)
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) { confirmingChanges(primaryAction, merges: true) }
            ToolbarItem(placement: .primaryAction) { confirmingChanges(moreMenu, merges: false) }
        }
        .task(id: LoadKey(pullRequest: pullRequest, refreshes: model.refreshes, isConnected: host.isConnected)) {
            guard host.isConnected else { return }
            await model.load(pullRequest, workspaceID: workspaceID)
        }
        .alert("Couldn’t Update \(pullRequest.numberText)", isPresented: $model.actionError.isPresent()) {
            Button("OK") {}
        } message: {
            Text(model.actionError ?? "")
        }
    }

    // MARK: - Overview

    /// Its state and title, above the overview's sections.
    private var header: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Label {
                    Text(pullRequest.stateName)
                } icon: {
                    Image(pullRequest.icon)
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(pullRequest.tint)
                Text(pullRequest.title)
                    .font(.title3.weight(.semibold))
                    .textSelection(.enabled)
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: - Actions

    /// What comes next for it: marking a draft ready, merging it while it's
    /// open, or reopening it once it's closed.
    @ViewBuilder
    private var primaryAction: some View {
        if model.isUpdating {
            ProgressView()
        } else {
            switch pullRequest.state {
            case .draft:
                Button("Ready for Review") { model.start(.markReady) }
            case .open:
                let methods = model.details?.mergeMethods ?? []
                let isConflicting = model.details?.mergeability == .conflicting
                // Waits on its details for the ways its repository merges.
                Menu("Merge") {
                    Section {
                        ForEach(methods, id: \.self) { method in
                            Button(method.title) { confirming = .merge(method) }
                                .disabled(isConflicting)
                        }
                    } header: {
                        if isConflicting { Text("Resolve its conflicts first") }
                    }
                    Toggle("Delete Branch After Merging", isOn: $model.deletesBranch)
                }
                .disabled(methods.isEmpty)
            case .closed:
                Button("Reopen") { model.start(.reopen) }
            case .merged:
                EmptyView()
            }
        }
    }

    /// Asks before the change a control started, a merge or the rest, so
    /// the question points at that control.
    private func confirmingChanges(_ control: some View, merges: Bool) -> some View {
        control.confirmationDialog(
            confirming?.title(for: pullRequest) ?? "",
            isPresented: Binding {
                if case .merge = confirming { merges } else { !merges && confirming != nil }
            } set: { isPresented in
                if !isPresented { confirming = nil }
            },
            titleVisibility: .visible, presenting: confirming
        ) { confirmation in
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
    }

    /// What else can be done with it, and its link.
    private var moreMenu: some View {
        Menu {
            if pullRequest.isOpen {
                Section {
                    if pullRequest.state == .open {
                        Button("Convert to Draft", systemImage: "pencil") { model.start(.convertToDraft) }
                    }
                    Button("Close Pull Request…", systemImage: "xmark.circle", role: .destructive) { confirming = .close }
                }
                .disabled(model.isUpdating)
            }
            Section {
                Button("Open on GitHub", systemImage: "arrow.up.right") { host.openOnGitHub([pullRequest], of: taskID) }
                Button("Copy Link", systemImage: "link") { Pasteboard.copy(pullRequest.url.absoluteString) }
            }
        } label: {
            Label("More", systemImage: "ellipsis")
        }
    }

    // MARK: - Files

    @ViewBuilder
    private var files: some View {
        if let stage = model.stage, let repository = pullRequest.local?.repository, let workspaceID {
            if model.files.isEmpty {
                ContentUnavailableView("No Changes", systemImage: "doc.richtext")
            } else {
                let workspace = WorkspaceRef(hostID: host.id, workspaceID: workspaceID)
                List {
                    Section {
                        ForEach(model.files) { file in
                            NavigationLink(value: Route.fileDiff(workspace, file: file, repository: repository, stage: stage)) {
                                ChangedFileLabel(file: file)
                            }
                        }
                    } header: {
                        ChangedFilesHeader(fileCount: model.files.count, lines: model.files.lineTotal)
                    }
                }
            }
        } else if let error = model.filesError {
            ContentUnavailableView("Files Unavailable", systemImage: "doc.questionmark", description: Text(error))
        } else {
            ProgressView()
        }
    }
}
