/// Shared by the resting and expanded action buttons so their handoff agrees.
enum ComposerSendState {
    case send, transcribing, sending, stop

    var isBusy: Bool { self == .transcribing || self == .sending }
}
