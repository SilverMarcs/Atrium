import SwiftUI

/// A prompt's text in its bubble. A prompt another agent wrote is gray rather
/// than tinted, so the user's own stand out. Both platforms fly a copy of it in
/// when it's sent.
struct PromptBubble: View {
    static let cornerRadius: CGFloat = 20
    static let inset: CGFloat = 12
    #if os(macOS)
    static let verticalInset: CGFloat = 10
    #else
    static let verticalInset = inset
    #endif

    let text: String
    var questionAnswers: [TranscriptQuestionAnswer]?
    var isFromAgent = false
    /// The app's accent, which an off-screen render doesn't pick up by itself,
    /// so it also tints the bubble's controls.
    var accent: Color = .accentColor
    /// The moving composer draws the background separately as it changes size.
    var showsBackground = true
    @Environment(\.skillNames) private var skillNames
    @Environment(\.promptPreviewLength) private var previewLength

    var body: some View {
        Group {
            if let questionAnswers, !questionAnswers.isEmpty {
                VStack(alignment: .leading) {
                    ForEach(questionAnswers.enumerated(), id: \.offset) { _, item in
                        VStack(alignment: .leading) {
                            Text(item.question)
                                .foregroundStyle(.secondary)
                            Text(item.answer)
                                .bold()
                        }
                    }
                }
                .textSelection(.enabled)
            } else {
                ExpandableText(text: text, maxCharacters: previewLength, skillNames: skillNames, skillTint: accent)
            }
        }
            .padding(.horizontal, Self.inset)
            .padding(.vertical, Self.verticalInset)
            .background {
                if showsBackground {
                    Rectangle().fill(isFromAgent ? AnyShapeStyle(.background.secondary) : AnyShapeStyle(accent.quinary))
                }
            }
            .clipShape(.rect(cornerRadius: Self.cornerRadius))
            .tint(accent)
    }
}
