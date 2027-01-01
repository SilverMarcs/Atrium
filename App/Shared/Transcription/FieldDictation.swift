import SwiftUI

/// Dictates into a form's text fields, one field at a time, inserting each
/// transcript as the composer does.
@MainActor
@Observable
final class FieldDictation {
    let dictation = ComposerDictation()
    /// The field the recording, or a recording to retry, is for.
    private var field: AnyHashable?
    @ObservationIgnored private var text: Binding<String>?
    private(set) var feedback: ComposerFeedback?

    /// Whether a recording is starting, under way or being transcribed.
    var isActive: Bool { dictation.isActive }

    func cancel() { dictation.cancel() }

    /// Whether a recording for another field is under way, or waiting to be retried.
    func isBusy(elsewhere field: AnyHashable) -> Bool {
        dictation.hasSession && self.field != field
    }

    func toggle(_ field: AnyHashable, text: Binding<String>, using settings: DictationSettings) {
        guard settings.isEnabled, !isBusy(elsewhere: field) else { return }
        self.field = field
        self.text = text
        dictation.toggle(provider: OpenAITranscriber(apiKey: settings.apiKey), feedback: { [weak self] kind in
            self?.feedback = ComposerFeedback(kind: kind)
        }) { [weak self] transcript in
            guard let self, let text = self.text else { return }
            text.wrappedValue = ComposerDictationInsertion(transcript: transcript, draft: text.wrappedValue, selection: nil)
                .applying(to: text.wrappedValue)
            feedback = ComposerFeedback(kind: .transcriptReady)
        }
    }

    func retry(using settings: DictationSettings) {
        guard let field, let text else { return }
        toggle(field, text: text, using: settings)
    }
}

/// Dictates into the text field beside it, once an OpenAI key is saved in Settings.
struct FieldDictationButton: View {
    let dictation: FieldDictation
    let field: AnyHashable
    @Binding var text: String
    @Environment(DictationSettings.self) private var settings

    var body: some View {
        if settings.isEnabled {
            let isBusyElsewhere = dictation.isBusy(elsewhere: field)
            let state = isBusyElsewhere
                ? ComposerDictationButtonState.ready
                : ComposerDictationButtonState(dictation: dictation.dictation, isSending: false)
            Button {
                dictation.toggle(field, text: $text, using: settings)
            } label: {
                // The composer's touch target, reaching past the symbol
                // without pushing the field or the row out.
                DictationSymbol(state: state, isExpanded: false)
                    .frame(width: ComposerDictationButton.inlineWidth)
                    .padding(.vertical, 8)
                    .contentShape(.rect)
                    .padding(.horizontal, -(ComposerDictationButton.inlineWidth - 20) / 2)
                    .padding(.vertical, -8)
            }
            .buttonStyle(.borderless)
            .dictationControl(state, isEnabled: !isBusyElsewhere) { dictation.cancel() }
        }
    }
}

/// Ends a form's recording with the form, and explains one that fails.
private struct FieldDictationLifecycle: ViewModifier {
    let dictation: FieldDictation
    @Environment(DictationSettings.self) private var settings

    func body(content: Content) -> some View {
        content
            .onChange(of: settings.isEnabled) {
                if !settings.isEnabled { dictation.cancel() }
            }
            .onDisappear { dictation.cancel() }
            .dictationErrorAlert(dictation.dictation) { dictation.retry(using: settings) }
            #if os(iOS)
            .sensoryFeedback(trigger: dictation.feedback) { _, event in event?.kind.sensoryFeedback }
            .sensoryFeedback(.error, trigger: dictation.dictation.error) { _, error in error != nil }
            #endif
    }
}

extension View {
    func fieldDictation(_ dictation: FieldDictation) -> some View {
        modifier(FieldDictationLifecycle(dictation: dictation))
    }
}
