import SwiftUI

/// A toggle keeps the branch subtitle visible in the menu.
struct FolderPicker: View {
    let scope: ProjectScope

    var body: some View {
        ForEach(scope.taskFolders) { folder in
            row(folder)
        }
    }

    private func row(_ folder: ProjectFolder) -> some View {
        Toggle(isOn: Binding(get: { scope.selected?.key == folder.key }, set: { _ in scope.selectedFolder = folder.key })) {
            Text(folder.name)
            if let status = folder.status {
                Text(status.shownBranch)
            }
        }
    }
}
