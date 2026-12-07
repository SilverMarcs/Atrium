import SwiftUI

/// Picks where a new chat works in its project's repository: in a new
/// worktree on its own branch, which its agent names, or in the project
/// folder as it is. Shown only for a project folder that is a repository's
/// main checkout. A row of the new chat's pickers, above the composer.
struct NewChatCheckoutPicker: View {
    let host: HostClient
    let draft: TaskDraft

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
                        Text(repository.shownBranch)
                    } icon: {
                        Image(systemName: TaskStartCheckout.current.symbolName)
                    }
                    .tag(TaskStartCheckout.current)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                NewChatPickerLabel(title: draft.checkout.title) {
                    Image(systemName: draft.checkout.symbolName)
                        .resizable()
                        .scaledToFit()
                }
            }
            .menuOrder(.fixed)
            .accessibilityLabel("Checkout")
            .accessibilityValue(draft.checkout.title)
        }
    }
}
