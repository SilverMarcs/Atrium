import SwiftUI

/// Start, finish or retry dictation on one Mac.
struct ComposerDictationButton: View {
    let composer: TaskComposer
    let isExpanded: Bool
    let hostID: String
    @Environment(HostDirectory.self) private var hosts

    #if os(macOS)
    static let inlineWidth: CGFloat = 36
    #else
    /// A comfortable touch target beside the field's text.
    static let inlineWidth: CGFloat = 44
    #endif

    private func color(for state: ComposerDictationButtonState) -> Color {
        switch state {
        case .recording: .accentColor
        case .retry: .orange
        default: .secondary
        }
    }

    var body: some View {
        let state = ComposerDictationButtonState(dictation: composer.dictation, isSending: composer.isSubmittingDictation)
        let color = color(for: state)
        Button {
            composer.toggleDictation(on: hostID, in: hosts.connections)
        } label: {
            // Use the field's line height so the spinner can't make a one-line composer taller.
            Text("M")
                .hidden()
                .accessibilityHidden(true)
                .overlay { DictationSymbol(state: state, isExpanded: isExpanded) }
                .frame(width: Self.inlineWidth)
                .padding(.vertical, 8)
                .contentShape(.rect)
        }
        .foregroundStyle(color)
        .tint(color)
        .disabled(!state.isEnabled)
        .accessibilityLabel(state.label)
        .accessibilityValue(state.value)
        .help(state == .recording ? "Finish dictation and transcribe" : state.label)
        .contextMenu {
            if state == .retry {
                Button("Discard Recording", systemImage: "trash", role: .destructive) {
                    composer.dictation.cancel()
                }
            }
        }
    }
}

/// Shared with the task list when a chat is recording in the background.
struct RecordingMic: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: "mic.fill")
            .symbolEffect(.pulse, isActive: !reduceMotion)
    }
}

private struct DictationSymbol: View {
    let state: ComposerDictationButtonState
    let isExpanded: Bool
    @ScaledMetric(relativeTo: .body) private var size = 20

    // Changing the symbol's font or image scale gives it a separate animation
    // during keyboard movement. Scale the same glyph with the composer instead.
    #if os(macOS)
    private let inlineScale: CGFloat = 13.0 / 18
    private let expandedScale: CGFloat = 1
    #else
    private let inlineScale: CGFloat = 18.0 / 23
    /// A touch under full size, so the microphone sits level with the
    /// expanded row's other controls.
    private let expandedScale: CGFloat = 0.95
    #endif

    var body: some View {
        Group {
            switch state {
            case .starting, .transcribing:
                ProgressView()
                    #if os(iOS)
                    .controlSize(.regular)
                    #else
                    .controlSize(.small)
                    #endif
            case .ready, .recording, .sending:
                Group {
                    if state == .recording {
                        RecordingMic()
                    } else {
                        Image(systemName: "mic")
                    }
                }
                .font(.body.weight(.medium))
                .scaleEffect(isExpanded ? expandedScale : inlineScale)
            case .retry:
                Image(systemName: "arrow.clockwise")
            }
        }
        .imageScale(.large)
        .frame(width: size, height: size)
    }
}
