import SwiftUI

/// A single-line command field with a permanent terminal keys menu beside it.
struct CommandInputBar: View {
    let command: WireCommand
    @Bindable var console: CommandConsole

    @FocusState private var isFocused: Bool

    var body: some View {
        ComposerInlineBar(isFocused: $isFocused, isAboveKeyboard: isFocused) {
            TextField(command.isRunning ? "Reply" : "Run a command", text: $console.draft)
                .font(.body.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(command.isRunning ? .send : .go)
                .onSubmit(submit)
        } action: {
            CommandKeysMenu { console.perform(.key($0)) }
                .labelStyle(.iconOnly)
                .font(.title2)
                .foregroundStyle(.secondary)
                .tint(.secondary)
                .frame(width: ComposerMetrics.restingButtonSize, height: ComposerMetrics.restingButtonSize)
                .contentShape(.circle)
                .buttonStyle(.plain)
                .composerButtonGlass()
                .disabled(!command.isRunning)
        }
    }

    private func submit() {
        console.submit()
        isFocused = false
    }
}
