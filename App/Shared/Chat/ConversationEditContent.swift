import SwiftUI

struct ConversationEditContent: View {
    let edit: ConversationMessageEdit

    var body: some View {
        Text(edit.queuedImageCount > 0 ? "Editing queued message · \(edit.queuedImageCount) images" : "Editing queued message")
            .font(.caption)
            .foregroundStyle(.secondary)
        if let error = edit.errorMessage {
            Text(error).font(.caption).foregroundStyle(.red)
        }
    }
}
