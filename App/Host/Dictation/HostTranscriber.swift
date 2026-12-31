import AudioToolbox
import Foundation
import TinyASR

/// Serialize CPU and memory use across clients, away from the host's main actor.
/// The recognizer and decoded audio are released after each clip.
actor HostTranscriber {
    private nonisolated struct Word: Decodable {
        var text: String
        var join: Bool?
    }

    private nonisolated enum Failure: LocalizedError {
        case invalidAudio, transcription
        var errorDescription: String? {
            switch self {
            case .invalidAudio: "The host couldn’t read this recording."
            case .transcription: "TinyASR couldn’t transcribe this recording."
            }
        }
    }

    func transcribe(_ audio: Data) throws -> String {
        // Four minutes at 64 kbps plus room for the container and encoder.
        guard !audio.isEmpty, audio.count <= 3 * 1024 * 1024 else { throw Failure.invalidAudio }
        let model = try DictationModel.load()
        defer { tinyasr_free(model) }
        tinyasr_set_threads(model, 4)
        let text = try Self.recognize(audio, model: model, beam: 4)
        // Beam search can suppress an entire repeated phrase. Try greedy
        // decoding once before treating a non-silent clip as empty.
        return text.isEmpty ? try Self.recognize(audio, model: model, beam: 1) : text
    }

    private nonisolated static func recognize(_ audio: Data, model: OpaquePointer, beam: UInt32) throws -> String {
        guard let file = tinyasr_file_new(model, "en", beam, nil, 0) else { throw Failure.transcription }
        defer { tinyasr_file_free(file) }
        tinyasr_file_set_context(file, "Diffs app", "SwiftUI Xcode GitHub iOS macOS TestFlight Codex Claude", nil, 0)

        let decoder = JSONDecoder()
        var text = ""
        func drain() throws {
            while let result = tinyasr_file_next(file) {
                let words = try decoder.decode([Word].self, from: Data(bytes: result, count: strlen(result)))
                for word in words {
                    if !text.isEmpty, word.join != true { text += " " }
                    text += word.text
                }
            }
        }

        try Self.decode(audio as NSData) { samples, count in
            tinyasr_file_push(file, samples, count)
            try drain()
        }
        tinyasr_file_finish(file)
        try drain()
        return text
    }

    /// Read the M4A from memory. Core Audio converts to TinyASR's 16 kHz mono
    /// floats in bounded blocks without writing a recording to the host's disk.
    private nonisolated static func decode(_ audio: NSData, consume: (UnsafePointer<Float>, Int) throws -> Void) throws {
        let context = Unmanaged.passUnretained(audio).toOpaque()
        defer { withExtendedLifetime(audio) {} }
        var input: AudioFileID?
        let status = AudioFileOpenWithCallbacks(context, { context, offset, requested, buffer, actual in
            let data = Unmanaged<NSData>.fromOpaque(context).takeUnretainedValue()
            guard offset >= 0, offset <= data.length else { return kAudioFilePositionError }
            let count = min(Int(requested), data.length - Int(offset))
            data.getBytes(buffer, range: NSRange(location: Int(offset), length: count))
            actual.pointee = UInt32(count)
            return noErr
        }, nil, { context in
            Int64(Unmanaged<NSData>.fromOpaque(context).takeUnretainedValue().length)
        }, nil, kAudioFileM4AType, &input)
        guard status == noErr, let input else { throw Failure.invalidAudio }
        defer { AudioFileClose(input) }
        var source = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: source))
        guard AudioFileGetProperty(input, kAudioFilePropertyDataFormat, &size, &source) == noErr,
              source.mFormatID == kAudioFormatMPEG4AAC, source.mChannelsPerFrame == 1 else {
            throw Failure.invalidAudio
        }
        var file: ExtAudioFileRef?
        guard ExtAudioFileWrapAudioFileID(input, false, &file) == noErr, let file else { throw Failure.invalidAudio }
        defer { ExtAudioFileDispose(file) }
        var format = AudioStreamBasicDescription(mSampleRate: 16_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 4, mFramesPerPacket: 1,
            mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
        guard ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat, size, &format) == noErr else {
            throw Failure.invalidAudio
        }
        var total = 0
        try withUnsafeTemporaryAllocation(of: Float.self, capacity: 16_000) { samples in
            while true {
                try Task.checkCancellation()
                var frames = UInt32(samples.count)
                var buffers = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: 1, mDataByteSize: frames * 4, mData: samples.baseAddress))
                guard ExtAudioFileRead(file, &frames, &buffers) == noErr else { throw Failure.invalidAudio }
                if frames == 0 { break }
                total += Int(frames)
                guard total <= 16_000 * 245 else { throw Failure.invalidAudio }
                try consume(samples.baseAddress!, Int(frames))
            }
        }
    }
}
