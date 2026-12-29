import SwiftUI

/// Original attachments and submission errors shown with the edit draft.
struct ConversationEditContent: View {
    let edit: ConversationMessageEdit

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
            .padding()
        }
    }
}
