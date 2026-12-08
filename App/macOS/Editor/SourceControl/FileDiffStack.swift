import SwiftUI

/// One file in a stack of diffs: which change of it, and how many lines it
/// adds and removes when that's known before its diff loads.
struct FileDiffItem: Identifiable, Hashable {
    let reference: GitDiffReference
    var added: Int?
    var removed: Int?

    var id: GitDiffReference { reference }

    init(_ file: GitChangedFile, in repository: URL, stage: GitDiffStage, added: Int? = nil, removed: Int? = nil) {
        reference = GitDiffReference(
            repositoryRootURL: repository,
            fileURL: file.fileURL,
            repositoryRelativePath: file.repositoryRelativePath,
            stage: stage,
            kind: file.kind
        )
        self.added = added
        self.removed = removed
    }

    var file: GitChangedFile {
        GitChangedFile(fileURL: reference.fileURL, repositoryRelativePath: reference.repositoryRelativePath, kind: reference.kind)
    }
}

extension DiffLayout {
    /// The layout diffs take when this one is preferred: side by side only
    /// where both columns have room, at least `sideBySideWidth`.
    func fitting(sideBySide fits: Bool) -> DiffLayout {
        self == .sideBySide && fits ? .sideBySide : .unified
    }

    /// The least width that has room for both columns.
    static let sideBySideWidth: CGFloat = 720
}

/// Files' sections for a list: each file's disclosure row, as the file
/// tree's, which folds it and has its actions in its context menu, pinned
/// to the top while its diff, read as the diff first shows, scrolls under
/// it. Generated files and big diffs stay folded behind a button.
struct FileDiffSections: View {
    let project: Project
    let files: [FileDiffItem]
    /// The files' repository when they're its uncommitted changes, which
    /// their context menus stage, unstage or discard; nil otherwise.
    let status: GitRepositoryStatus?
    let model: FileDiffStackModel
    let layout: DiffLayout

    var body: some View {
        ForEach(files) { item in
            Section {
                diff(of: item)
            } header: {
                header(of: item)
            }
        }
    }

    /// Styled as a row, over a section header's own style.
    private func header(of item: FileDiffItem) -> some View {
        FileDiffHeader(project: project, item: item, status: status, model: model)
            .font(.body)
            .foregroundStyle(.primary)
            .stackRow()
    }

    @ViewBuilder
    private func diff(of item: FileDiffItem) -> some View {
        if !model.isCollapsed(item.reference) {
            FileDiffBody(project: project, item: item, model: model, layout: layout)
                .stackRow()
        }
    }
}

extension View {
    /// A row of a list of diffs: edge to edge, with no rule under it.
    func stackRow() -> some View {
        listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
    }
}

/// A file's disclosure row: its path, change and counts, folding its diff
/// on click.
private struct FileDiffHeader: View {
    let project: Project
    let item: FileDiffItem
    let status: GitRepositoryStatus?
    let model: FileDiffStackModel
    @Environment(AppModel.self) private var app

    private var reference: GitDiffReference { item.reference }

    var body: some View {
        let isExpanded = !model.isCollapsed(reference)
        Button {
            model.toggleCollapsed(reference)
        } label: {
            HStack(spacing: 6) {
                DisclosureChevron(isExpanded: isExpanded)
                Image(nsImage: FileIcon.image(for: reference.fileURL))
                    .resizable()
                    .frame(width: 16, height: 16)
                path
                Spacer(minLength: 8)
                if let added = item.added ?? model.counts(of: reference)?.added,
                   let removed = item.removed ?? model.counts(of: reference)?.removed {
                    LineCounts(added: added, removed: removed)
                        .font(.caption)
                }
                // Filled for a change in the index or a commit, outlined for one only in the working tree.
                GitStatusBadge(kind: reference.kind, staged: reference.stage != .unstaged)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
        .help(reference.repositoryRelativePath)
        .contextMenu { menu }
    }

    /// The file's name after its folder, dimmed, cut from the front when narrow.
    private var path: some View {
        let path = reference.repositoryRelativePath
        let name = (path as NSString).lastPathComponent
        return Text("\(Text(path.dropLast(name.count)).foregroundStyle(.secondary))\(name)")
            .lineLimit(1)
            .truncationMode(.head)
    }

    @ViewBuilder
    private var menu: some View {
        if let status {
            switch reference.stage {
            case .staged:
                Button("Unstage Changes", systemImage: "tray.and.arrow.up") {
                    Task { await project.git.model.unstage([item.file], in: status) }
                }
                Divider()
            case .unstaged:
                Button("Stage Changes", systemImage: "tray.and.arrow.down") {
                    Task { await project.git.model.stage([item.file], in: status) }
                }
                Button("Discard Changes…", systemImage: "arrow.uturn.backward", role: .destructive) {
                    project.git.model.prompt = .discard([item.file], status)
                }
                Divider()
            case .commit, .comparison:
                EmptyView()
            }
        }
        Group {
            Button("Open File", systemImage: "doc") {
                project.editor.openFile(reference.fileURL)
            }
            Button("Show in Files", systemImage: "sidebar.trailing") {
                project.reveal(reference.fileURL)
                app.openProjectTab(.files, in: project)
            }
        }
        .disabled(reference.kind == .deleted)
        Divider()
        Button("Copy Path", systemImage: "doc.on.doc") {
            Pasteboard.copy(reference.repositoryRelativePath)
        }
    }
}

/// A file's diff in its section, loaded as it first shows, or a button to
/// show it when it's folded for being generated or big.
private struct FileDiffBody: View {
    let project: Project
    let item: FileDiffItem
    let model: FileDiffStackModel
    let layout: DiffLayout
    @Environment(\.editorFontSize) private var fontSize
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let reason = model.foldReason(of: item) {
            FoldedDiff(reason: reason) { model.reveal(item.reference) }
        } else {
            let request = model.request(for: item.reference, style: .init(layout: layout, isDark: colorScheme == .dark, fontSize: fontSize))
            content
                .task(id: request) { await model.load(request, in: project) }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase(of: item.reference) {
        case nil, .loading:
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, minHeight: 44)
        case .text(let diff):
            DiffLinesText(diff: diff)
        case .image(let old, let new):
            ImageDiffView(old: old, new: new, kind: item.reference.kind)
                .frame(height: 220)
        case .message(let message):
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        }
    }
}

/// Stands in for a diff that's folded until asked for.
private struct FoldedDiff: View {
    let reason: String
    let show: () -> Void

    var body: some View {
        HStack {
            Text(reason)
                .foregroundStyle(.secondary)
            Button("Show Diff", action: show)
                .controlSize(.small)
        }
        .font(.callout)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
    }
}

/// Loads and keeps the diffs a stack of file sections shows, and which
/// sections are folded. A diff that can change, any but a commit's, is read
/// again once its repository is reloaded, keeping the old one on screen
/// until the new one arrives.
@MainActor
@Observable
final class FileDiffStackModel {
    enum Phase {
        case loading
        case text(RenderedDiff)
        case image(old: Data?, new: Data?)
        case message(String)
    }

    /// How a diff is drawn.
    struct Style: Hashable {
        var layout: DiffLayout
        var isDark: Bool
        var fontSize: CGFloat
    }

    /// One diff as asked for: drawn some way, after some reload.
    struct Request: Hashable {
        let reference: GitDiffReference
        let style: Style
        let generation: Int
    }

    /// Diffs longer than this stay folded until asked for.
    static let largeLineCount = 400
    /// Diffs bigger than this, in bytes, stay folded too, though they change
    /// few lines: a minified file's one line takes seconds to lay out.
    static let largeByteCount = 256 * 1024

    private struct Entry {
        /// What the phase was made for; nil while the first load runs.
        var request: Request?
        var phase: Phase
        var counts: GitLineCounts?
        /// How many bytes the diff's text is, once it's read.
        var byteCount: Int?
    }

    private enum Raw {
        case text(String)
        case image(old: Data?, new: Data?)
        case failed(String)
    }

    private var entries: [GitDiffReference: Entry] = [:]
    /// Each diff as last read from the host, kept to draw it again another way.
    @ObservationIgnored private var raw: [GitDiffReference: (generation: Int, raw: Raw)] = [:]
    /// How many times each repository was reloaded.
    private var generations: [URL: Int] = [:]
    /// Each repository as last seen, to tell when it changes.
    @ObservationIgnored private var statuses: [URL: GitRepositoryStatus] = [:]
    /// Whether files show folded unless toggled, as Collapse All leaves them.
    private(set) var foldsAll = false
    /// The files toggled away from `foldsAll`.
    private var toggled: Set<GitDiffReference> = []
    private var collapsedRepositories: Set<URL> = []
    private var revealed: Set<GitDiffReference> = []

    func phase(of reference: GitDiffReference) -> Phase? { entries[reference]?.phase }

    /// What a diff adds and removes, once it's loaded.
    func counts(of reference: GitDiffReference) -> GitLineCounts? { entries[reference]?.counts }

    func isCollapsed(_ reference: GitDiffReference) -> Bool { foldsAll != toggled.contains(reference) }

    func toggleCollapsed(_ reference: GitDiffReference) {
        if toggled.remove(reference) == nil { toggled.insert(reference) }
    }

    /// Folds every file to its header, or unfolds them all.
    func setFoldsAll(_ folds: Bool) {
        foldsAll = folds
        toggled = []
    }

    /// Whether a repository's files are hidden under its line.
    func isCollapsed(repository: URL) -> Bool { collapsedRepositories.contains(repository) }

    func toggleCollapsed(repository: URL) {
        if collapsedRepositories.remove(repository) == nil { collapsedRepositories.insert(repository) }
    }

    /// Shows a folded diff.
    func reveal(_ reference: GitDiffReference) {
        revealed.insert(reference)
    }

    /// Why a diff stays folded: a generated file, or more changed lines than
    /// are worth reading in place, as its item says or, without counts, once
    /// it's read. Nil once revealed.
    func foldReason(of item: FileDiffItem) -> String? {
        guard !revealed.contains(item.reference) else { return nil }
        if Self.isGenerated(item.reference.repositoryRelativePath) { return "Generated file" }
        // The diff's own counts once read, as `load` folds by them.
        let changedLines = counts(of: item.reference).map { $0.added + $0.removed }
            ?? item.added.flatMap { added in item.removed.map { added + $0 } }
        return Self.largeReason(changedLines: changedLines, bytes: entries[item.reference]?.byteCount)
    }

    /// Why a diff this big stays folded; nil when it's small enough to draw.
    private static func largeReason(changedLines: Int?, bytes: Int?) -> String? {
        if let changedLines, changedLines > largeLineCount {
            return "Large diff · \(changedLines) changed lines"
        }
        if let bytes, bytes > largeByteCount {
            return "Large diff · \(bytes.formatted(.byteCount(style: .file)))"
        }
        return nil
    }

    func request(for reference: GitDiffReference, style: Style) -> Request {
        Request(reference: reference, style: style, generation: generation(of: reference))
    }

    /// Reads a repository's diffs that can change again where they show.
    func reload(_ repository: URL) {
        generations[repository, default: 0] += 1
        raw = raw.filter { $0.key.repositoryRootURL != repository || !Self.canChange($0.key) }
    }

    /// Forgets every diff read and the files toggled or revealed, as when
    /// the stack shows other files; Collapse All and folded repositories stay.
    func removeDiffs() {
        entries = [:]
        raw = [:]
        toggled = []
        revealed = []
    }

    /// Reloads each repository that changed since it was last seen.
    func update(_ repositories: [GitRepositoryStatus]) {
        for status in repositories where statuses[status.repositoryRootURL] != status {
            statuses[status.repositoryRootURL] = status
            reload(status.repositoryRootURL)
        }
    }

    /// Loads a diff as asked, unless it's shown so already.
    func load(_ request: Request, in project: Project) async {
        let reference = request.reference
        if let entry = entries[reference] {
            guard entry.request != request else { return }
        } else {
            entries[reference] = Entry(phase: .loading)
        }

        let raw: Raw
        if let cached = self.raw[reference], cached.generation == request.generation {
            raw = cached.raw
        } else {
            let fetched = await Self.fetch(reference, in: project)
            if Task.isCancelled, case .failed = fetched { return }
            // Kept even when this load is no longer wanted: it's the same text however it's drawn.
            self.raw[reference] = (request.generation, fetched)
            guard !Task.isCancelled else { return }
            raw = fetched
        }

        var counts: GitLineCounts?
        var byteCount: Int?
        let phase: Phase
        switch raw {
        case .failed(let message):
            phase = .message(message)
        case .image(let old, let new):
            phase = .image(old: old, new: new)
        case .text(let hunks):
            let presentation = GitDiffPresentation(raw: hunks)
            let kinds = presentation.lineKinds.values
            let lines = GitLineCounts(added: kinds.count { $0 == .added }, removed: kinds.count { $0 == .removed })
            counts = lines
            byteCount = hunks.utf8.count
            if Self.largeReason(changedLines: lines.added + lines.removed, bytes: byteCount) != nil,
               !revealed.contains(reference) {
                // Folded now its size is known; drawn once it's revealed.
                entries[reference] = Entry(phase: .loading, counts: lines, byteCount: byteCount)
                return
            }
            if presentation.lineKinds.isEmpty {
                phase = .message(hunks.isEmpty ? "No diff available." : "Binary file not shown.")
            } else {
                phase = .text(await RenderedDiff.render(
                    presentation,
                    fileExtension: reference.fileURL.pathExtension.lowercased(),
                    layout: request.style.layout,
                    fontSize: request.style.fontSize,
                    isDark: request.style.isDark
                ))
            }
        }
        guard !Task.isCancelled else { return }
        entries[reference] = Entry(request: request, phase: phase, counts: counts ?? entries[reference]?.counts,
                                   byteCount: byteCount ?? entries[reference]?.byteCount)
    }

    private func generation(of reference: GitDiffReference) -> Int {
        Self.canChange(reference) ? generations[reference.repositoryRootURL] ?? 0 : 0
    }

    /// Whether a diff can change: any but a commit's, as a branch's head
    /// moves and its checkout's files change.
    private static func canChange(_ reference: GitDiffReference) -> Bool {
        if case .commit = reference.stage { false } else { true }
    }

    private static func fetch(_ reference: GitDiffReference, in project: Project) async -> Raw {
        do {
            if FileTypes.isImage(reference.fileURL.path) {
                guard case .images(let old, let new) = try await project.git(.imageDiff(reference), in: reference.repositoryRootURL) else {
                    throw HostClientError.unexpectedReply
                }
                return .image(old: old, new: new)
            }
            guard case .diff(let hunks) = try await project.git(.diff(reference), in: reference.repositoryRootURL) else {
                throw HostClientError.unexpectedReply
            }
            return .text(hunks)
        } catch {
            return .failed("Couldn’t load the diff: \(error.localizedDescription)")
        }
    }

    /// Lock files and minified sources, which tools write rather than people.
    private static func isGenerated(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        return generatedNames.contains(name) || [".lock", ".min.js", ".min.css"].contains { name.hasSuffix($0) }
    }

    private static let generatedNames: Set<String> = [
        "Package.resolved", "package-lock.json", "npm-shrinkwrap.json", "pnpm-lock.yaml", "bun.lockb",
        "go.sum", "Cartfile.resolved",
    ]
}
