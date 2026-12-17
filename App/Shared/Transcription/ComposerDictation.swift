import AVFoundation
import Foundation
#if os(iOS)
import UIKit
#endif

/// The microphone makes one recording at a time, whichever composer it's for.
/// On iOS that recording carries on while its chat is closed or the app is in
/// the background, so the task list shows where it is.
@MainActor
@Observable
final class DictationMicrophone {
    static let shared = DictationMicrophone()

    /// The dictation recording, or starting to, if any.
    fileprivate(set) var owner: ComposerDictation?

    /// Whether this dictation is the one recording.
    func isRecording(_ dictation: ComposerDictation) -> Bool {
        owner === dictation && dictation.isRecording
    }
}

@MainActor
@Observable
final class ComposerDictation {
    private(set) var isRecording = false {
        didSet {
            #if os(iOS)
            guard isRecording != oldValue else { return }
            UIApplication.shared.isIdleTimerDisabled = isRecording
            #endif
        }
    }
    private(set) var isBusy = false
    var error: String?
    var isActive: Bool { isRecording || isBusy }
    private(set) var sessionID = UUID()
    private var finishRecording: (() -> Void)?
    private var recorder: AVAudioRecorder?
    private var operation: Task<Void, Never>?
    /// Finishes a recording that reaches `maximumDuration`.
    @ObservationIgnored private var limit: Task<Void, Never>?
    #if os(iOS)
    @ObservationIgnored private var interruptionObserver: (any NSObjectProtocol)?
    #endif

    private var microphone: DictationMicrophone { .shared }

    /// A recording finishes on its own after this long, and is transcribed
    /// into the draft like one finished by hand.
    static let maximumDuration = Duration.seconds(4 * 60)

    /// Stops recording and transcribes what was recorded into the draft.
    func finishAndTranscribe() {
        guard isRecording else { return }
        finishRecording?()
    }

    @concurrent private static func samples(from url: URL) async throws -> Data {
        let audio = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: false)
        guard audio.processingFormat.sampleRate == 16_000, audio.processingFormat.channelCount == 1,
              audio.length > 0, audio.length <= 5 * 60 * 16_000,
              let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length))
        else { throw CocoaError(.fileReadCorruptFile) }
        try audio.read(into: buffer)
        guard let samples = buffer.int16ChannelData?[0] else { throw CocoaError(.fileReadCorruptFile) }
        return Data(bytes: samples, count: Int(buffer.frameLength) * 2)
    }

    private func stopRecording(on host: HostClient, destination: VoiceDestination, locale: String?, append: @escaping @MainActor (String) -> Void) {
        guard let recorder else { return }
        finishRecording = nil
        let url = recorder.url
        recorder.stop()
        self.recorder = nil
        isRecording = false
        recordingEnded()
        isBusy = true
        // Leaving the app right after finishing still gets the transcript.
        let hold = BackgroundHold("Transcribe Dictation")
        operation = Task {
            defer {
                try? FileManager.default.removeItem(at: url)
                isBusy = false
                hold.end()
            }
            do {
                let text: String
                if let locale {
                    text = try await AppleSpeechEngine.transcribe(locale, file: url)
                } else {
                    let pcm = try await Self.samples(from: url)
                    try Task.checkCancellation()
                    guard case .dictation(let transcript) = try await host.request(.dictation(destination: destination, pcm: pcm))
                    else { throw HostClientError.unexpectedReply }
                    text = transcript
                }
                try Task.checkCancellation()
                if !text.isEmpty { append(text) }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func start(
        host: HostClient,
        destination: VoiceDestination,
        feedback: @escaping @MainActor (ComposerFeedback.Kind) -> Void,
        append: @escaping @MainActor (String) -> Void
    ) {
        guard !isActive else { return }
        error = nil
        sessionID = UUID()
        takeMicrophone()
        isBusy = true
        operation = Task {
            defer { isBusy = false }
            do {
                let locale: String?
                if destination.kind == .device {
                    locale = try await AppleSpeechEngine.prepare(Locale.preferredLanguages.first ?? Locale.current.identifier)
                } else {
                    guard case .done = try await host.request(.dictation(destination: destination, pcm: nil))
                    else { throw HostClientError.unexpectedReply }
                    locale = nil
                }
                try Task.checkCancellation()
                // Pin the destination for the complete recording, including background completion.
                finishRecording = { [weak self] in
                    self?.stopRecording(on: host, destination: destination, locale: locale, append: append)
                }
                #if os(macOS)
                let allowed = await AVCaptureDevice.requestAccess(for: .audio)
                #else
                let allowed = await AVAudioApplication.requestRecordPermission()
                #endif
                guard allowed else {
                    throw NSError(domain: "Dictation", code: 1, userInfo: [NSLocalizedDescriptionKey: "Allow microphone access in Settings to dictate."])
                }
                try Task.checkCancellation()
                #if os(iOS)
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.record, mode: .default)
                // Recording otherwise suppresses the microphone-ready and
                // Send haptics while the audio session is active.
                try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
                try session.setActive(true)
                observeInterruptions()
                #endif
                let url = URL.temporaryDirectory.appending(path: "dictation-\(UUID().uuidString).wav")
                let recorder = try AVAudioRecorder(url: url, settings: [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: 16_000,
                    AVNumberOfChannelsKey: 1,
                    AVLinearPCMBitDepthKey: 16,
                    AVLinearPCMIsFloatKey: false,
                    AVLinearPCMIsBigEndianKey: false,
                ])
                self.recorder = recorder
                guard recorder.record() else { throw CocoaError(.fileWriteUnknown) }
                isRecording = true
                recordingStarted()
                feedback(.recordingStarted)
            } catch {
                let wasCancelled = Task.isCancelled
                cancel()
                if !wasCancelled { self.error = error.localizedDescription }
            }
        }
    }

    /// Stops recording if necessary, then waits until the transcript is appended.
    /// Cancellation or a failed transcription must never send a partial draft.
    func finish(session: UUID) async -> Bool {
        guard session == sessionID else { return false }
        // Permission/recorder startup may still be in flight.
        if isBusy, let operation { await operation.value }
        guard session == sessionID, error == nil else { return false }
        if isRecording { finishRecording?() }
        if let operation { await operation.value }
        return session == sessionID && error == nil && !isActive
    }

    func cancel() {
        sessionID = UUID()
        finishRecording = nil
        operation?.cancel()
        operation = nil
        if let recorder {
            recorder.stop()
            try? FileManager.default.removeItem(at: recorder.url)
        }
        recorder = nil
        isRecording = false
        recordingEnded()
    }

    private func recordingStarted() {
        let session = sessionID
        limit = Task { [weak self] in
            try? await Task.sleep(for: Self.maximumDuration)
            guard let self, !Task.isCancelled, sessionID == session else { return }
            finishAndTranscribe()
        }
    }

    private func recordingEnded() {
        limit?.cancel()
        limit = nil
        releaseMicrophone()
    }

    /// Another composer's recording ends where this one starts: one still
    /// recording is transcribed into its own draft, one still starting is
    /// dropped.
    private func takeMicrophone() {
        if let other = microphone.owner, other !== self {
            if other.isRecording { other.finishRecording?() } else { other.cancel() }
        }
        microphone.owner = self
    }

    /// Only the recording composer gives up the audio session, so another
    /// composer's cancel can't stop its recording.
    private func releaseMicrophone() {
        guard microphone.owner === self else { return }
        microphone.owner = nil
        #if os(iOS)
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
            self.interruptionObserver = nil
        }
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        // Back to the system's default: left on .record, the session would
        // silence everything the app plays until it relaunches.
        try? session.setCategory(.soloAmbient, mode: .default)
        #endif
    }

    #if os(iOS)
    /// A call, Siri or another app's recording pauses the recorder; it picks
    /// up in the same file once the system says it can.
    private func observeInterruptions() {
        guard interruptionObserver == nil else { return }
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            let info = notification.userInfo
            guard let type = info?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: type) == .ended,
                  let options = info?[AVAudioSessionInterruptionOptionKey] as? UInt,
                  AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume) else { return }
            MainActor.assumeIsolated { self?.resumeAfterInterruption() }
        }
    }

    private func resumeAfterInterruption() {
        guard isRecording, let recorder, !recorder.isRecording else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        recorder.record()
    }

    #endif
}
