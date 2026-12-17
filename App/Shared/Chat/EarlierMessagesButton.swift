import SwiftUI

struct EarlierMessagesButton: View {
    let item: HostTask
    @State private var loading = false

    var body: some View {
        if item.host.conversations.pages[item.task.id]?.hasEarlier == true {
            Button {
                loading = true
                Task {
                    defer { loading = false }
                    _ = await item.host.perform(.loadEarlier(taskID: item.task.id))
                }
            } label: {
                Label(loading ? "Loading…" : "Load Earlier Messages", systemImage: "arrow.up.circle")
            }
            .disabled(loading)
            .controlSize(.small)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
    }
}
