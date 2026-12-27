/// Sending owns its progress indicator; finishing dictation on its own
/// shows progress in the dictation button instead.
nonisolated enum ComposerDictationButtonState {
    case ready, recording, transcribing, retry

    init(isRecording: Bool, isBusy: Bool, isSending: Bool, canRetry: Bool) {
        if isSending { self = .ready }
        else if isBusy { self = .transcribing }
        else if isRecording { self = .recording }
        else if canRetry { self = .retry }
        else { self = .ready }
    }

    var label: String {
        switch self {
        case .ready: "Dictate"
        case .recording: "Finish Dictation"
        case .transcribing: "Transcribing"
        case .retry: "Retry Transcription"
        }
    }

    var value: String {
        switch self {
        case .ready: "Ready"
        case .recording: "Recording"
        case .transcribing: "Processing"
        case .retry: "Recording available"
        }
    }
}
