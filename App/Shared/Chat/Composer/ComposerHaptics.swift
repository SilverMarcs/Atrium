import SwiftDictation
import SwiftUI

struct ComposerHaptics: ViewModifier {
    let composer: TaskComposer
    let item: HostTask?

    func body(content: Content) -> some View {
        content
            #if os(iOS)
            .sensoryFeedback(trigger: composer.feedback) { _, event in
                event?.kind.sensoryFeedback
            }
            .sensoryFeedback(.error, trigger: composer.dictation.error) { _, error in error != nil }
            .sensoryFeedback(.error, trigger: item?.host.actionError) { _, error in error != nil }
            #endif
    }
}

#if os(iOS)
extension ComposerFeedback.Kind {
    var sensoryFeedback: SensoryFeedback {
        switch self {
        case .recordingStarted, .transcriptReady: .impact(weight: .light, intensity: 0.8)
        case .send: .impact(weight: .medium, intensity: 0.7)
        case .stop, .scratchpad: .impact(weight: .light, intensity: 0.7)
        }
    }
}
#endif
