import Foundation

nonisolated enum HostProtocol {
    /// Display limits for previews, diffs and file searches.
    static let maxPreviewImageBytes: Int64 = 8 * 1024 * 1024
    static let maxDiffBytes = 2 * 1024 * 1024
    static let maxFoundFiles = 200
    /// Native picker limit. Each image travels in its own signed upload.
    static let maxPromptImages = min(10, T3ComposerDefaults.attachmentLimit)
}

/// Serialization at the Swift and JavaScript boundary.
nonisolated enum HostCodec {
    static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        // Avoid inflating base64 attachment data during the handoff to WebKit.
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
