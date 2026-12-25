import SwiftUI

/// The Files tab: the project's folders as a tree, with the file picked in
/// it beside it while expanded, or the two taking turns in the inspector.
struct FilesTabView: View {
    @Bindable var tab: FilesTab
    let project: Project
    @Environment(AppModel.self) private var app
    @Environment(\.isStageExpanded) private var isExpanded

    var body: some View {
        let tree = project.fileTree
        let folders = isExpanded && app.isListColumnHidden ? [] : tree.shownFolders
        ListDetailLayout(showsDetail: $tab.showsDetail, listWidth: 160) {
            FileTreeView(project: project, tab: tab)
        } detail: {
            if let editor = tab.editor {
                EditorTabView(tab: editor)
            } else {
                ContentUnavailableView("No File Selected", systemImage: "doc")
            }
        }
        // The inspector's menu still lists the tree's files while the editor covers it.
        .onChange(of: folders, initial: true) { _, folders in tree.follow(folders) }
        .onDisappear { tree.follow([]) }
        // A file revealed, or looked for, needs the tree in view.
        .onChange(of: tree.pendingRevealID, initial: true) { _, id in
            if id != nil { showTree() }
        }
        .onChange(of: tree.searchFocusTrigger) { showTree() }
    }

    private func showTree() {
        tab.showsDetail = false
        app.isListColumnHidden = false
    }
}
