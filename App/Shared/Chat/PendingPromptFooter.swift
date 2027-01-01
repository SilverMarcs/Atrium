import SwiftUI

/// Under a prompt sent from here, what its bubble can't say by itself: work
/// this device still does before sending it, that it waits for the agent's
/// turn to end, or that it wasn't sent. A prompt on its way has none; the
/// status below the conversation shows the agent taking it.
struct PendingPromptFooter: View {
    /// Between it and the bubble above.
    static let gap: CGFloat = 6

    let prompt: PendingPrompt
    let retry: () -> Void
    /// Takes it back into the composer.
    let edit: () -> Void
    @Environment(PromptFlights.self) private var flights: PromptFlights?

    var body: some View {
        // Nothing to say under a bubble that hasn't landed.
        let isFlying = flights?.flight(for: prompt.timelineID) != nil
        Group {
            if let failure = prompt.failure {
                HStack(spacing: 6) {
                    Label("Not sent", systemImage: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                        .help(failure)
                    Text(failure)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                    Button("Retry", action: retry)
                        .buttonStyle(.borderless)
                    Button("Edit", systemImage: "pencil", action: edit)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Edit")
                }
            } else if let status = Self.status(of: prompt) {
                Text(status)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .padding(.trailing, 8)
        .animation(isFlying ? nil : .easeOut(duration: 0.15)) { $0.opacity(isFlying ? 0 : 1) }
        // On its own clock, as a prompt's state changes without animating.
        .transition(.opacity.animation(.easeOut(duration: 0.15)))
    }

    /// Whether the prompt has anything to say under its bubble.
    static func hasContent(_ prompt: PendingPrompt) -> Bool {
        prompt.failure != nil || status(of: prompt) != nil
    }

    private static func status(of prompt: PendingPrompt) -> LocalizedStringKey? {
        switch prompt.state {
        case .preparing(let preparation): preparation.caption
        case .sent where prompt.isOverdue: "Sends when this turn ends"
        default: nil
        }
    }
}

extension PendingPrompt.Preparation {
    /// What a prompt says under its bubble meanwhile, if it takes a while.
    var caption: LocalizedStringKey? {
        switch self {
        case .transcribing: "Transcribing…"
        case .uploading: "Uploading files…"
        case .rewinding, .takingFromQueue, .waiting: nil
        }
    }

    /// What the bubble shows while it has no text yet.
    var placeholder: String? { self == .transcribing ? PromptBubble.dictationPlaceholder : nil }
}
