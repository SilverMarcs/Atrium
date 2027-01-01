import SwiftDictationUI
import SwiftUI

/// Edits a copy so Cancel leaves the original card unchanged. A quote is
/// answered in a form under its passage, like an agent's question; a paste
/// is edited as it is.
struct ComposerTextAttachmentSheet: View {
    let save: (ComposerTextAttachment) -> Void
    @State private var attachment: ComposerTextAttachment
    @State private var dictation = FieldDictation()
    @FocusState private var isFocused: Bool
    @Environment(\.dismiss) private var dismiss

    init(attachment: ComposerTextAttachment, save: @escaping (ComposerTextAttachment) -> Void) {
        self.save = save
        _attachment = State(initialValue: attachment)
    }

    var body: some View {
        let isQuote = attachment.kind == .quote
        let title: LocalizedStringKey = isQuote ? "Quote" : "Pasted Text"
        NavigationStack {
            Group {
                if isQuote { quoteForm } else { pasteEditor(title) }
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
                    // A quote can go without a reply, though not mid-dictation.
                    .disabled(isQuote ? dictation.isActive : !attachment.text.contains { !$0.isWhitespace })
                }
            }
        }
        .fieldDictation(dictation)
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 520, minHeight: 300, idealHeight: 440)
        #else
        .presentationDetents(isQuote ? [.medium, .large] : [.large])
        #endif
    }

    private var quoteForm: some View {
        Form {
            Section {
                HStack(alignment: .top) {
                    TextField("Reply", text: $attachment.text, prompt: Text("Your reply"), axis: .vertical)
                        .focused($isFocused)
                        #if os(macOS)
                        .labelsHidden()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        #endif
                    FieldDictationButton(dictation: dictation, field: attachment.id, text: $attachment.text)
                }
            } header: {
                Text(attachment.passagePreview)
                    .textCase(nil)
                    .textSelection(.enabled)
                    .accessibilityLabel("Quote: \(attachment.passagePreview)")
            }
        }
        .formStyle(.grouped)
        .onAppear { isFocused = true }
    }

    private func pasteEditor(_ title: LocalizedStringKey) -> some View {
        TextEditor(text: $attachment.text)
            .font(.body)
            .lineSpacing(2)
            .scrollContentBackground(.hidden)
            .accessibilityLabel(title)
            .padding(12)
    }
}
