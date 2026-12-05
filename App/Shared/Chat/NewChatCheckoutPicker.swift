import SwiftUI

/// Picks where a new chat works in its project's repository: in a new
/// worktree on its own branch, which its agent names, or in the project
/// folder as it is. Shown only for a project folder that is a repository's
/// main checkout. On iPhone and iPad it's a row of the new chat's pickers; on
/// Mac a menu in the composer's row, after the permission menu.
struct NewChatCheckoutPicker: View {
    let host: HostClient
    let draft: TaskDraft
    var isComposerRow = false

    var body: some View {
        if let repository = host.startingRepository(in: draft.workspaceID) {
            Menu {
                Picker("Checkout", selection: Binding(
                    get: { draft.checkout },
                    set: { checkout in host.updateDraft(draft.id) { $0.checkout = checkout } }
                )) {
                    Label(TaskStartCheckout.worktree.title, systemImage: TaskStartCheckout.worktree.symbolName)
                        .tag(TaskStartCheckout.worktree)
                    Label {
                        Text(TaskStartCheckout.current.title)
                        Text(repository.branchName ?? "Detached HEAD")
                    } icon: {
                        Image(systemName: TaskStartCheckout.current.symbolName)
                    }
                    .tag(TaskStartCheckout.current)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                label
            }
            .menuOrder(.fixed)
            .help(draft.checkout.title)
            .accessibilityLabel("Checkout")
            .accessibilityValue(draft.checkout.title)
        }
    }

    @ViewBuilder
    private var label: some View {
        if isComposerRow {
            // As the permission menu before it.
            Label(draft.checkout.title, systemImage: draft.checkout.symbolName)
                .labelStyle(.iconOnly)
                .font(.title2)
                .foregroundStyle(.secondary)
                .frame(width: ComposerBarLayout.menuControlSize, height: ComposerBarLayout.menuControlSize)
                .contentShape(.circle)
        } else {
            NewChatPickerLabel(title: draft.checkout.title) {
                Image(systemName: draft.checkout.symbolName)
                    .resizable()
                    .scaledToFit()
            }
        }
    }
}
