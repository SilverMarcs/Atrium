import SwiftUI

/// Leave connection progress to the toolbar while hosts are being reached.
struct TasksPlaceholder: View {
    @Environment(\.chatSync) private var sync
    let isLoaded: Bool
    let isRefreshing: Bool
    let isSearching: Bool
    let isEmpty: Bool

    var body: some View {
        if !isLoaded || (isEmpty && isRefreshing) {
            if sync == .idle { ProgressView().controlSize(.large) }
        } else if isEmpty, sync == .idle || sync.failure != nil {
            if isSearching {
                ContentUnavailableView.search
            } else {
                ContentUnavailableView(
                    "No Tasks",
                    systemImage: "bubble.left.and.bubble.right",
                    description: Text("Start a task here or on your host.")
                )
            }
        }
    }
}
