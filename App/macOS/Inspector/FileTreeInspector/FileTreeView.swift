import SwiftUI

/// A project's files on its host, each of its folders at the top, folders
/// loading as they're expanded. The file selected shows beside the tree
/// while expanded, or in its place in the inspector; a double click opens it
/// in a tab of its own.
struct FileTreeView: View {
    let project: Project
    let tab: FilesTab
    @AppStorage("showHiddenFiles") private var showHiddenFiles = false
    @Environment(\.isStageExpanded) private var isExpanded
    @State private var pendingTrash: FileEntry?
    @State private var revealScrollTask: Task<Void, Never>?

    private var model: FileTreeModel { project.fileTree }
    /// Where a new file goes from the tree's own menu: the primary project folder.
    private var rootPath: String { project.root.filePath }

    var body: some View {
        @Bindable var model = model
        let rows = model.rows(showsHidden: showHiddenFiles)
        ScrollViewReader { proxy in
            List(selection: $model.selectedID) {
                if model.hasActiveFilter, model.isTruncated {
                    Text("Showing the first \(HostProtocol.maxFoundFiles) matches.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(rows) { row in
                    FileTreeRowView(row: row, project: project)
                        .tag(row.id)
                        .listRowInsets(.vertical, 0)
                        .listRowSeparator(.hidden)
                }
            }
            .scrollContentBackground(.hidden)
            .environment(\.fileTreeAction, handle)
            .onKeyPress(.rightArrow) { setSelectedFolder(expanded: true, in: rows) }
            .onKeyPress(.leftArrow) { setSelectedFolder(expanded: false, in: rows) }
            .contextMenu(forSelectionType: String.self) { _ in
            } primaryAction: { ids in
                for id in ids where !isFolder(id) {
                    project.editor.openFile(URL(filePath: id))
                }
            }
            .contextMenu {
                if project.isLocal {
                    Button("New File", systemImage: "doc.badge.plus") { handle(.create(in: rootPath, isFolder: false)) }
                    Button("New Folder", systemImage: "folder.badge.plus") { handle(.create(in: rootPath, isFolder: true)) }
                    Divider()
                }
                Toggle("Show Hidden Files", isOn: $showHiddenFiles)
            }
            .safeAreaBar(edge: .top) {
                SearchBar(
                    text: $model.searchText,
                    placeholder: "Search for Files",
                    focusTrigger: model.searchFocusTrigger,
                    isLoading: model.isSearching,
                    onSubmit: submitSearch
                ) {
                    Button(action: toggleChangedFilter) {
                        Image(systemName: model.showChangedOnly ? "plusminus.circle.fill" : "plusminus.circle")
                            .foregroundStyle(model.showChangedOnly ? Color.accentColor : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Show only changed files")
                }
                .padding(.horizontal, 10)
                .padding(.top, 3)
            }
            .onChange(of: model.shownFolders) { _, folders in
                model.follow(folders)
            }
            // The tree's selection is the file shown beside it, and while
            // they take turns none, so a click on any file shows it. It
            // follows its folders again on the way back from a file pushed
            // over it, which kept it alive but out of view.
            .onAppear {
                model.follow(model.shownFolders)
                guard model.pendingRevealID == nil else { return }
                let shown = isExpanded ? tab.editor?.fileURL.filePath : nil
                if model.selectedID != shown { model.selectedID = shown }
            }
            .onDisappear {
                revealScrollTask?.cancel()
                model.follow([])
            }
            // A revealed file's row appears once the folders above it have loaded.
            .onChange(of: model.pendingRevealID.flatMap { id in rows.contains { $0.id == id } ? id : nil }, initial: true) { _, id in
                if let id { scrollToFile(id, using: proxy) }
            }
            // A file the tree couldn't show when revealed isn't jumped to later.
            .onChange(of: showHiddenFiles) { model.pendingRevealID = nil }
            .onChange(of: model.rootPaths) {
                if !model.submittedSearchText.isEmpty { model.find() }
            }
            .onChange(of: model.searchText) {
                if model.searchText.isEmpty && !model.submittedSearchText.isEmpty { model.clearSearch() }
            }
            .onChange(of: model.hasActiveFilter) { _, isFiltered in
                model.pendingRevealID = nil
                if isFiltered {
                    model.savedExpandedIDs = model.savedExpandedIDs ?? model.expandedIDs
                } else if let saved = model.savedExpandedIDs {
                    model.expandedIDs = saved
                    model.savedExpandedIDs = nil
                }
            }
            .onChange(of: model.filteredNodes) { _, nodes in
                guard let nodes else { return }
                model.collapsedRoots.subtract(nodes.keys)
                expandAll(nodes.values.flatMap(\.self))
            }
            .onChange(of: model.selectedID) { _, id in
                guard let id, !isFolder(id) else { return }
                let isRevealed = model.pendingRevealID == id
                if isRevealed { model.pendingRevealID = nil }
                show(id, isRevealed: isRevealed)
            }
            .alert("Move to Trash?", isPresented: Binding(get: { pendingTrash != nil }, set: { if !$0 { pendingTrash = nil } }), presenting: pendingTrash) { entry in
                Button("Move to Trash", role: .confirm) { Task { await model.trash(entry.path) } }
                Button("Cancel", role: .cancel) {}
            } message: { entry in
                Text("Are you sure you want to move “\(entry.name)” to the Trash?")
            }
        }
    }

    private func isFolder(_ path: String) -> Bool {
        if let row = model.rows(showsHidden: showHiddenFiles).first(where: { $0.id == path }) {
            return row.entry.isDirectory
        }
        return model.entries(in: path) != nil
    }

    private func scrollToFile(_ id: String, using proxy: ScrollViewProxy) {
        revealScrollTask?.cancel()
        revealScrollTask = Task {
            // Let the list create the row before scrolling to it.
            guard (try? await Task.sleep(for: .milliseconds(30))) != nil else { return }
            proxy.scrollTo(id, anchor: .center)
            if model.selectedID == id {
                model.pendingRevealID = nil
                show(id, isRevealed: true)
            } else {
                model.selectedID = id
            }
        }
    }

    /// Shows a file selected in the tree beside it, or in its place while
    /// they take turns, except one revealed, which keeps the tree in view.
    private func show(_ id: String, isRevealed: Bool) {
        let url = URL(filePath: id)
        if tab.editor?.fileURL != url { tab.show(url, in: project) }
        if !isRevealed { tab.showsDetail = true }
    }

    /// Opens or closes the selected folder from the keyboard, as an outline does.
    private func setSelectedFolder(expanded: Bool, in rows: [FileTreeRow]) -> KeyPress.Result {
        guard let id = model.selectedID, let row = rows.first(where: { $0.id == id }) else { return .ignored }
        if row.entry.isDirectory, row.isExpanded != expanded {
            withAnimation { model.setExpanded(expanded, row) }
            return .handled
        }
        if !expanded, row.depth > 0 {
            model.selectedID = (id as NSString).deletingLastPathComponent
            return .handled
        }
        return .ignored
    }

    private func toggleChangedFilter() {
        model.showChangedOnly.toggle()
    }

    private func submitSearch() {
        guard !model.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        model.submitSearch()
    }

    private func expandAll(_ nodes: [FileNode]) {
        for node in nodes {
            guard let children = node.children else { continue }
            model.expandedIDs.insert(node.id)
            expandAll(children)
        }
    }

    private func handle(_ action: FileTreeAction) {
        switch action {
        case .open(let entry):
            project.editor.openFile(entry.url)
        case .openInDefaultApp(let entry):
            NSWorkspace.shared.open(entry.url)
        case .revealInFinder(let entry):
            NSWorkspace.shared.activateFileViewerSelecting([entry.url])
        case .rename(let entry):
            model.renamingID = entry.id
        case .commitRename(let entry, let name):
            model.renamingID = nil
            guard name != entry.name else { return }
            Task { await model.rename(entry.path, to: name) }
        case .trash(let entry):
            pendingTrash = entry
        case .duplicate(let entry):
            Task { await model.duplicate(entry.path) }
        case .create(let folder, let isFolder):
            Task { await model.create(in: folder, isFolder: isFolder) }
        }
    }
}

enum FileTreeAction {
    case open(FileEntry)
    case openInDefaultApp(FileEntry)
    case revealInFinder(FileEntry)
    case rename(FileEntry)
    case commitRename(FileEntry, String)
    case trash(FileEntry)
    case duplicate(FileEntry)
    case create(in: String, isFolder: Bool)
}

/// One row of the tree, indented by its depth. A folder's row opens or
/// closes it when clicked.
private struct FileTreeRowView: View {
    let row: FileTreeRow
    let project: Project
    @ScaledMetric(relativeTo: .body) private var indent = 14

    var body: some View {
        if row.entry.isDirectory {
            Button {
                withAnimation { project.fileTree.setExpanded(!row.isExpanded, row) }
            } label: {
                content
            }
            .buttonStyle(.plain)
            .accessibilityValue(row.isExpanded ? "Expanded" : "Collapsed")
        } else {
            content
        }
    }

    private var content: some View {
        HStack(spacing: 4) {
            DisclosureChevron(isExpanded: row.isExpanded)
                .opacity(row.entry.isDirectory ? 1 : 0)
            FileRow(entry: row.entry, folder: row.folder, project: project)
        }
        .padding(.leading, CGFloat(row.depth) * indent)
        .fillsInspectorRow()
    }
}

/// A file or folder's name, with its change; a project folder's with the
/// branch it shows.
private struct FileRow: View {
    let entry: FileEntry
    /// The project folder, for its row at the top of the tree.
    let folder: ProjectFolder?
    let project: Project
    @Environment(\.fileTreeAction) private var perform
    @State private var editingName = ""
    @FocusState private var isFocused: Bool

    private var isRenaming: Bool { project.fileTree.renamingID == entry.id }

    var body: some View {
        HStack(spacing: 4) {
            Label {
                if isRenaming {
                    TextField("Name", text: $editingName)
                        .textFieldStyle(.plain)
                        .focused($isFocused)
                        .onSubmit { perform(.commitRename(entry, editingName.isEmpty ? entry.name : editingName)) }
                        .onExitCommand { perform(.commitRename(entry, entry.name)) }
                        .lineLimit(1)
                } else {
                    HStack(spacing: 6) {
                        Text(entry.name)
                            .truncationMode(.middle)
                        if let status = folder?.status {
                            Text(status.shownBranch)
                                .foregroundStyle(.secondary)
                                .truncationMode(.middle)
                        }
                    }
                    .lineLimit(1)
                }
            } icon: {
                Image(nsImage: FileIcon.image(for: entry.url, isDirectory: entry.isDirectory))
                    .resizable()
                    .frame(width: 16, height: 16)
            }
            Spacer()
            if let status = project.fileTree.status(of: entry.path) {
                Text(status.statusSymbol)
                    .font(.caption2)
                    .bold()
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .opacity(entry.isHidden ? 0.5 : 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .contextMenu { FileTreeContextMenu(entry: entry, isRoot: folder != nil, isLocal: project.isLocal) }
        .task(id: isRenaming) {
            guard isRenaming else { return }
            editingName = entry.name
            try? await Task.sleep(for: .milliseconds(50))
            isFocused = true
        }
    }
}

/// A file's or folder's actions. A project folder stays as it is: it's
/// never renamed, duplicated or trashed from here.
private struct FileTreeContextMenu: View {
    let entry: FileEntry
    let isRoot: Bool
    let isLocal: Bool
    @Environment(\.fileTreeAction) private var perform

    private var folder: String { entry.isDirectory ? entry.path : (entry.path as NSString).deletingLastPathComponent }

    var body: some View {
        if !entry.isDirectory {
            Button("Open in Tab", systemImage: "plus.square.on.square") { perform(.open(entry)) }
            if isLocal {
                Button("Open in Default App", systemImage: "macwindow") { perform(.openInDefaultApp(entry)) }
            }
        }
        // Files on another host can be read but not changed from here.
        if isLocal {
            Button("Reveal in Finder", systemImage: "folder") { perform(.revealInFinder(entry)) }
            Divider()
            if !isRoot {
                Button("Rename", systemImage: "pencil") { perform(.rename(entry)) }
                Button("Duplicate", systemImage: "doc.on.doc") { perform(.duplicate(entry)) }
                Button("Move to Trash", systemImage: "trash", role: .destructive) { perform(.trash(entry)) }
                Divider()
            }
            Button("New File", systemImage: "doc.badge.plus") { perform(.create(in: folder, isFolder: false)) }
            Button("New Folder", systemImage: "folder.badge.plus") { perform(.create(in: folder, isFolder: true)) }
        }
    }
}
