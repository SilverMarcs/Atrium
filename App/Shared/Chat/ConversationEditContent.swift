import SwiftUI

/// Original attachments and submission errors shown with the edit draft.
struct ConversationEditContent: View {
    let edit: ConversationMessageEdit
    /// Its distance from the sides, which lines it up with the composer below.
    let margin: CGFloat

    var body: some View {
        if !edit.images.isEmpty || edit.errorMessage != nil {
            VStack(alignment: .leading) {
                if !edit.images.isEmpty {
                    HStack {
                        ForEach(edit.images.enumerated(), id: \.offset) { index, data in
                            PromptPreview(data: data, host: edit.host, taskID: edit.taskID,
                                          messageID: edit.messageID, index: index)
                                .modifier(PromptImageSource(index: index))
                        }
                    }
                }
                if let error = edit.errorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .padding(.horizontal, margin)
            .padding(.vertical)
        }
    }
}
