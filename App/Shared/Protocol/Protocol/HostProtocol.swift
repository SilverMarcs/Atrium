import Foundation

/// The encrypted channel carries T3 frames and a small JSON side channel
/// for pairing, device state and services that need native access to the Mac.
nonisolated enum HostProtocol {
    static let version = 22
    /// Bounds a single message so a corrupt or hostile peer can't exhaust memory.
    static let maxMessageBytes = 16 * 1024 * 1024

    static let relayURL = URL(string: "wss://atrium-relay.lynksphere.com")!

    /// The Bonjour service hosts advertise on the local network, and the TXT
    /// record key carrying their host ID.
    static let localServiceType = "_atrium._tcp"
    static let localHostIDKey = "host"

    /// Caps on what a single reply carries, keeping requests cheap over the internet.
    static let maxPreviewImageBytes: Int64 = 8 * 1024 * 1024
    static let maxDiffBytes = 2 * 1024 * 1024
    /// The most of an audio or video file one reply carries.
    static let maxMediaRangeBytes = 2 * 1024 * 1024
    static let maxFoundFiles = 200
    /// Native picker limit. Each image travels in its own signed upload.
    static let maxPromptImages = min(10, T3ComposerDefaults.attachmentLimit)
}

/// Encodes frames for the wire. Dates travel as epoch seconds and binary data
/// as base64, which keeps messages compact and readable while debugging.
nonisolated enum HostCodec {
    static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        // Keep even slash-heavy base64 at 4/3 of the T3 image cap, below the frame limit.
        encoder.outputFormatting = .withoutEscapingSlashes
        encoder.dateEncodingStrategy = .secondsSince1970
        return try encoder.encode(value)
    }

    static func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(type, from: data)
    }
}

nonisolated extension HostProtocol {
    /// Where an app's host keeps its data. The released app keeps it under its
    /// name; test builds under their bundle ID, so each keeps its own.
    static func applicationSupportFolder(appBundleIdentifier identifier: String) -> URL {
        let folder = identifier == "com.SilverMarcs.Atrium" ? "Atrium" : identifier
        return URL.applicationSupportDirectory.appending(path: folder, directoryHint: .isDirectory)
    }
}
