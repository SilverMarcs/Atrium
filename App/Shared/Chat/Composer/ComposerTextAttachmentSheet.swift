import SwiftUI

/// Edits a copy so Cancel leaves the original card unchanged.
struct ComposerTextAttachmentSheet: View {
    let save: (ComposerTextAttachment) -> Void
    @State private var attachment: ComposerTextAttachment
    @State private var selection: TextSelection?
    @FocusState private var isFocused: Bool
    @Environment(\.dismiss) private var dismiss

    init(attachment: ComposerTextAttachment, save: @escaping (ComposerTextAttachment) -> Void) {
        self.save = save
        _attachment = State(initialValue: attachment)
    }

    var body: some View {
        let title: LocalizedStringKey = attachment.kind == .quote ? "Quote" : "Pasted Text"
        NavigationStack {
            TextEditor(text: $attachment.text, selection: $selection)
                .font(.body)
                .lineSpacing(2)
                .scrollContentBackground(.hidden)
                .accessibilityLabel(title)
                .padding(12)
                .focused($isFocused)
                .onAppear {
                    if attachment.kind == .quote {
                        isFocused = true
                        selection = TextSelection(insertionPoint: attachment.text.endIndex)
                    }
                }
                .navigationTitle(title)
                .toolbarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .cancel) { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(role: .confirm) {
                            save(attachment)
                            dismiss()
                        }
                        .disabled(!attachment.text.contains { !$0.isWhitespace })
                    }
                }
        }
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 520, minHeight: 300, idealHeight: 440)
        #endif
    }
}
