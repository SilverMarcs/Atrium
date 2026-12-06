import SwiftUI

/// The Files tab: the project's folders as a tree, with the file picked in
/// it beside it, or the two taking turns when too narrow for both.
struct FilesTabView: View {
    @Bindable var tab: FilesTab
    let project: Project

    var body: some View {
        ListDetailLayout(state: $tab.listDetail, backTitle: "Files", listWidth: 160) {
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
            if id != nil { tab.listDetail.showsDetail = false }
        }
        .onChange(of: project.fileTree.searchFocusTrigger) { tab.listDetail.showsDetail = false }
    }
}
