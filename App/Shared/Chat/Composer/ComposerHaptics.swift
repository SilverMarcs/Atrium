#if os(iOS)
import SwiftUI

struct ComposerHaptics: ViewModifier {
    let composer: TaskComposer
    let item: HostTask?

    func body(content: Content) -> some View {
        content
            .sensoryFeedback(trigger: composer.feedback) { _, event in
                feedback(for: event)
            }
            .sensoryFeedback(.error, trigger: composer.dictation.error) { _, error in error != nil }
            .sensoryFeedback(.error, trigger: item?.host.actionError) { _, error in error != nil }
    }

    private func feedback(for event: ComposerFeedback?) -> SensoryFeedback? {
        switch event?.kind {
        case .recordingStarted, .transcriptReady: .impact(weight: .light, intensity: 0.8)
        case .send: .impact(weight: .medium, intensity: 0.7)
        case .stop, .stash: .impact(weight: .light, intensity: 0.7)
        case nil: nil
        }
    }
}
#endif
