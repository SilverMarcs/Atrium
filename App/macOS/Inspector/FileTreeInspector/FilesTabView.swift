import SwiftUI

/// The Files tab: the project's folders as a tree, with the file picked in
/// it beside it while expanded, or the two taking turns in the inspector.
struct FilesTabView: View {
    @Bindable var tab: FilesTab
    let project: Project
    @Environment(AppModel.self) private var app

    var body: some View {
        ListDetailLayout(showsDetail: $tab.showsDetail, listWidth: 160) {
            FileTreeView(project: project, tab: tab)
        } detail: {
            if let editor = tab.editor {
                EditorTabView(tab: editor)
            } else {
                ContentUnavailableView("No File Selected", systemImage: "doc")
            }
        }
        // A file revealed, or looked for, needs the tree in view.
        .onChange(of: project.fileTree.pendingRevealID, initial: true) { _, id in
            if id != nil { showTree() }
        }
        .onChange(of: project.fileTree.searchFocusTrigger) { showTree() }
    }

    private func showTree() {
        tab.showsDetail = false
        app.isListColumnHidden = false
    }
}
