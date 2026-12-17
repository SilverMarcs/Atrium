import SwiftUI

/// Writes the reply to a quoted passage, laid out like an agent's question:
/// the passage above, the reply below.
struct ComposerQuoteSheet: View {
    let host: HostClient?
    let isNew: Bool
    let save: (ComposerQuote) -> Void
    @State private var dictation = ComposerDictation()
    @State private var selection: TextSelection?
    @State private var quote: ComposerQuote
    @Environment(\.dismiss) private var dismiss
    @FocusState private var isReplyFocused: Bool

    init(quote: ComposerQuote, host: HostClient?, isNew: Bool, save: @escaping (ComposerQuote) -> Void) {
        self.host = host
        self.isNew = isNew
        self.save = save
        _quote = State(initialValue: quote)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(alignment: .bottom, spacing: 4) {
                        TextField("Your reply", text: $quote.reply, selection: $selection,
                                  prompt: Text("Your reply"), axis: .vertical)
                            .focused($isReplyFocused)
                            .labelsHidden()
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let host {
                            ComposerDictationButton(dictation: dictation, host: host, start: startDictation)
                                .buttonStyle(.plain)
                                .frame(width: ComposerDictationButton.inlineWidth)
                        }
                    }
                } header: {
                    Text(quote.text)
                        .textCase(nil)
                        .textSelection(.enabled)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Quote")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isNew ? "Add" : "Done", systemImage: isNew ? "plus" : "checkmark", role: .confirm) {
                        save(quote)
                        dismiss()
                    }
                    .disabled(dictation.isActive)
                    #if os(iOS)
                    .labelStyle(.iconOnly)
                    #endif
                }
            }
            .modifier(ComposerDictationLifecycle(dictation: dictation))
            .onAppear { isReplyFocused = true }
        }
        #if os(iOS)
        .onDisappear { dictation.cancel() }
        #endif
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 520, minHeight: 300, idealHeight: 440)
        #endif
    }

    private func startDictation(host: HostClient, destination: VoiceDestination) {
        dictation.start(host: host, destination: destination, feedback: { _ in }) { transcript in
            let range: NSRange?
            if case .selection(let indices) = selection?.indices {
                range = NSRange(indices, in: quote.reply)
            } else {
                range = nil
            }
            let insertion = ComposerDictationInsertion(transcript: transcript, draft: quote.reply, selection: range)
            quote.reply = insertion.applying(to: quote.reply)
            selection = TextSelection(insertionPoint: String.Index(
                utf16Offset: insertion.range.location + insertion.text.utf16.count, in: quote.reply))
            isReplyFocused = true
        }
    }
}
