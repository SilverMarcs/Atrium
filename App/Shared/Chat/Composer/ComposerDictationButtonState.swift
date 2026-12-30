/// Send takes over progress while it waits for a transcript. A failed
/// recording remains available for Retry when dictation is idle.
enum ComposerDictationButtonState {
    case ready, starting, recording, transcribing, sending, retry

    init(dictation: ComposerDictation, isSending: Bool) {
        if isSending {
            self = .sending
            return
        }
        switch dictation.phase {
        case .idle: self = dictation.canRetry ? .retry : .ready
        case .starting: self = .starting
        case .recording: self = .recording
        case .transcribing: self = .transcribing
        }
    }

    var isEnabled: Bool {
        switch self {
        case .ready, .recording, .retry: true
        case .starting, .transcribing, .sending: false
        }
    }

    var label: String {
        switch self {
        case .ready: "Dictate"
        case .starting: "Starting Microphone"
        case .recording: "Finish Dictation"
        case .transcribing: "Transcribing"
        case .sending: "Sending Dictation"
        case .retry: "Retry Transcription"
        }
    }

    var value: String {
        switch self {
        case .ready: "Ready"
        case .recording: "Recording"
        case .starting, .transcribing, .sending: ""
        case .retry: "Recording available"
        }
    }
}
