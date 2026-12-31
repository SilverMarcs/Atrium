import AVFoundation
import Accelerate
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
    enum Phase { case idle, starting, recording, transcribing }

    private(set) var phase: Phase = .idle {
        didSet {
            #if os(iOS)
            guard isRecording != (oldValue == .recording) else { return }
            UIApplication.shared.isIdleTimerDisabled = isRecording
            #endif
        }
    }
    var isRecording: Bool { phase == .recording }
    private var isBusy: Bool { phase == .starting || phase == .transcribing }
    var error: String?
    private var pendingAudio: Data?
    /// Retries stay on the Mac this recording started with, even after switching chats.
    private(set) var hostID: String?
    /// Send waits only while dictation is recording or processing.
    var isActive: Bool { phase != .idle }
    var canRetry: Bool { pendingAudio != nil && !isActive }
    /// A failed recording still belongs to this composer until retry or discard.
    var hasSession: Bool { isActive || pendingAudio != nil }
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
    private func finishAndTranscribe() {
        guard isRecording else { return }
        finishRecording?()
    }

    func toggle(
        hostID: String,
        connections: HostConnections,
        feedback: @escaping @MainActor (ComposerFeedback.Kind) -> Void,
        append: @escaping @MainActor (String) -> Void
    ) {
        guard !isBusy else { return }
        error = nil
        if isRecording || canRetry {
            guard let hostID = self.hostID else { return }
            let url = recorder?.url
            if isRecording {
                // A quick second tap can leave an M4A with only a header.
                if let recorder, recorder.isRecording, recorder.currentTime < 0.1 {
                    cancel()
                    return
                }
                finishRecording = nil
                recorder?.stop()
                recorder = nil
                recordingEnded()
            }
            phase = .transcribing
            // Leaving the app right after finishing still gets the transcript.
            let hold = BackgroundHold("Transcribe Dictation")
            operation = Task {
                defer {
                    // A cancelled task may finish after another recording starts.
                    if !Task.isCancelled {
                        phase = .idle
                        if pendingAudio == nil { self.hostID = nil }
                    }
                    hold.end()
                }
                do {
                    let audio = if let url {
                        try await Self.readRecording(at: url)
                    } else {
                        pendingAudio
                    }
                    try Task.checkCancellation()
                    guard let audio else {
                        cancel()
                        return
                    }
                    pendingAudio = audio
                    // Pairing the same Mac again replaces its client.
                    guard let host = connections.host(hostID) else { throw HostClientError.notConnected }
                    let text = try await host.transcribe(audio: audio)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    try Task.checkCancellation()
                    guard !text.isEmpty else {
                        // Invalidate any waiting Send so it leaves the draft alone.
                        cancel()
                        return
                    }
                    self.pendingAudio = nil
                    append(text)
                } catch {
                    if !Task.isCancelled { self.error = error.localizedDescription }
                }
            }
        } else {
            sessionID = UUID()
            self.hostID = hostID
            takeMicrophone()
            finishRecording = { [weak self] in
                self?.toggle(hostID: hostID, connections: connections, feedback: feedback, append: append)
            }
            phase = .starting
            operation = Task {
                do {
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
                    MediaPlayer.relinquishAudio()
                    let session = AVAudioSession.sharedInstance()
                    try session.setCategory(.playAndRecord, mode: .default,
                                            options: [.duckOthers, .allowBluetoothA2DP, .defaultToSpeaker])
                    // Recording otherwise suppresses the microphone-ready and
                    // Send haptics while the audio session is active.
                    try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
                    try session.setActive(true)
                    observeInterruptions()
                    #endif
                    let url = URL.temporaryDirectory.appending(path: "dictation-\(UUID().uuidString).m4a")
                    let recorder = try AVAudioRecorder(url: url, settings: [
                        AVFormatIDKey: kAudioFormatMPEG4AAC,
                        AVSampleRateKey: 24_000,
                        AVNumberOfChannelsKey: 1,
                        AVEncoderBitRateKey: 64_000,
                    ])
                    self.recorder = recorder
                    guard recorder.record() else { throw CocoaError(.fileWriteUnknown) }
                    phase = .recording
                    recordingStarted()
                    feedback(.recordingStarted)
                } catch {
                    guard !Task.isCancelled else { return }
                    cancel()
                    self.error = error.localizedDescription
                }
            }
        }
    }

    @concurrent
    private static func readRecording(at url: URL) async throws -> Data? {
        defer { try? FileManager.default.removeItem(at: url) }
        let audio = try Data(contentsOf: url)
        guard !audio.isEmpty else { return nil }
        // If local analysis fails, let the transcriber try the original audio.
        return (try? isSilent(at: url)) == true ? nil : audio
    }

    /// Check the mono recording in small windows so pauses don't dilute a quiet word.
    nonisolated private static func isSilent(at url: URL) throws -> Bool {
        let file = try AVAudioFile(forReading: url)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1024),
              let samples = buffer.floatChannelData?[0] else { return false }
        while file.framePosition < file.length {
            try file.read(into: buffer)
            guard buffer.frameLength > 0 else { break }
            let window = UnsafeBufferPointer(start: samples, count: Int(buffer.frameLength))
            if vDSP.rootMeanSquare(window) > 0.001 { return false } // -60 dBFS
        }
        return true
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
        return session == sessionID && error == nil && !hasSession
    }

    func cancel(keepingAudio: Bool = false) {
        if !keepingAudio { pendingAudio = nil }
        if pendingAudio == nil { hostID = nil }
        error = nil
        sessionID = UUID()
        finishRecording = nil
        operation?.cancel()
        operation = nil
        if let recorder {
            recorder.stop()
            try? FileManager.default.removeItem(at: recorder.url)
        }
        recorder = nil
        phase = .idle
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
        // Restore the default so later app sounds don't duck music again.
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
