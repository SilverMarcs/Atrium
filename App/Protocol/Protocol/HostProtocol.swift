import Foundation

/// Constants shared by every host and client.
///
/// A client exchanges `ClientFrame` and `ServerFrame` messages with each
/// host: over XPC with the Mac's own, otherwise on a Noise-encrypted channel,
/// directly on the local network when the host is there and through the relay
/// otherwise. Requests carry an id
/// and receive exactly one `HostReply`; state arrives as `HostEvent`s for the
/// topics a client follows, first in full and then as changes. Anything a peer
/// doesn't recognize decodes as `.unknown` and is ignored, and the task
/// list's rows decode field by field, skipping rows they can't read, so a
/// field another build changed costs only that field. Versions also let peers opt into
/// binary frames and pagination without breaking older builds.
nonisolated enum HostProtocol {
    static let version = 16
    static let binaryFrameVersion = 16
    static let transcriptPagingVersion = 16
    /// Per encrypted message, unchanged for legacy peers and the relay.
    static let maxMessageBytes = 16 * 1024 * 1024
    /// One logical frame, split into consecutive authenticated messages if needed.
    static let maxFrameBytes = 64 * 1024 * 1024

    /// The Diffs relay every host and client connect through. Development
    /// builds can point at a local relay with `DIFFS_RELAY_URL`.
    static let relayURL: URL = {
        #if DEBUG
        if let override = ProcessInfo.processInfo.environment["DIFFS_RELAY_URL"], let url = URL(string: override) {
            return url
        }
        #endif
        return URL(string: "wss://atrium-relay.lynksphere.com")!
    }()

    /// The Bonjour service hosts advertise on the local network, and the TXT
    /// record key carrying their host ID.
    static let localServiceType = "_atrium._tcp"
    static let localHostIDKey = "host"

    /// Caps on what a single reply carries, keeping requests cheap over the internet.
    static let maxPreviewTextBytes: Int64 = 512 * 1024
    static let maxPreviewImageBytes: Int64 = 8 * 1024 * 1024
    static let maxDiffBytes = 2 * 1024 * 1024
    /// The most of an original media file one reply carries.
    static let maxMediaRangeBytes = 2 * 1024 * 1024
    static let maxFoundFiles = 300
    /// Images one prompt can attach. Hosts accept JPEG only.
    static let maxPromptImages = 10
    /// Files one prompt can attach besides images, and their size together,
    /// which binary frames carry as they are.
    static let maxPromptFiles = 10
    static let maxPromptFileBytes = 20 * 1024 * 1024
    /// The part of a first prompt used to name a chat and its worktree.
    static let maxNamingCharacters = 1000
    static let maxSearchFiles = 100
    static let maxSearchMatches = 1000
}

/// Both sides start in JSON, with dates as epoch seconds. A new host advertises
/// binary frames in its hello, a new client in its authentication request.
nonisolated enum HostCodec {
    struct TooLarge: LocalizedError {
        var errorDescription: String? {
            "This transfer is too large for the connection. Try fewer or smaller files."
        }
    }

    /// One writer per connection. Legacy deltas have no revision check, so
    /// after a failed delivery they must wait for the next full snapshot.
    struct Writer {
        private var missingSnapshots: Set<String> = []

        mutating func encode(_ frame: some Encodable, binary: Bool) throws -> Data? {
            guard let response = frame as? ServerFrame else { return try HostCodec.encode(frame, binary: binary) }
            return try encode(response) { try HostCodec.encode($0, binary: binary) }
        }

        /// Encodes the host's frame as `encode` does, in place of one too large saying so.
        mutating func encode(_ response: ServerFrame, with encode: (ServerFrame) throws -> Data) throws -> Data? {
            if case .event(.transcriptChanged(let id, _)) = response, missingSnapshots.contains(id) { return nil }
            do {
                let data = try encode(response)
                if case .event(.transcript(let id, _)) = response { missingSnapshots.remove(id) }
                return data
            } catch let error as TooLarge {
                let fallback: ServerFrame
                switch response {
                case .reply(let id, _):
                    fallback = .reply(id: id, reply: .failed(message: error.localizedDescription))
                case .event(.transcript(let id, _)), .event(.transcriptChanged(let id, _)):
                    missingSnapshots.insert(id)
                    fallback = .event(.transcriptUnavailable(taskID: id, message: error.localizedDescription))
                case .event(.transcriptUpdate(let id, _)):
                    fallback = .event(.transcriptUnavailable(taskID: id, message: error.localizedDescription))
                default: throw error
                }
                return try encode(fallback)
            }
        }
    }

    static func encode(_ value: some Encodable, binary: Bool = false) throws -> Data {
        let data: Data
        if binary {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            data = try encoder.encode(value)
        } else {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .secondsSince1970
            encoder.outputFormatting = .withoutEscapingSlashes
            data = try encoder.encode(value)
        }
        // A legacy frame must fit in a single message with its authentication tag.
        guard data.count <= (binary ? HostProtocol.maxFrameBytes : HostProtocol.maxMessageBytes - 16) else {
            throw TooLarge()
        }
        return data
    }

    static func decode<Value: Decodable>(_ type: Value.Type, from data: Data, binary: Bool = false) throws -> Value {
        if binary, data.starts(with: "bplist00".utf8) {
            return try PropertyListDecoder().decode(type, from: data)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(type, from: data)
    }
}

/// A request from a client. The host answers every frame with a
/// `ServerFrame.reply` carrying the same id, including requests it doesn't know.
///
/// A request that changes something can carry a key. The host performs each
/// key once per device and answers a repeat with the first success, so a
/// client that lost the reply to a prompt can send it again without the agent
/// getting it twice.
nonisolated struct ClientFrame: Codable, Sendable {
    var id: UInt32
    var request: HostRequest
    var key: UUID?
    var protocolVersion: Int?

    init(id: UInt32, request: HostRequest, key: UUID? = nil) {
        self.id = id
        self.request = request
        self.key = key
        switch request {
        case .authenticate, .pair: protocolVersion = HostProtocol.version
        default: break
        }
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UInt32.self, forKey: .id)
        request = (try? container.decode(HostRequest.self, forKey: .request)) ?? .unsupported
        key = try? container.decodeIfPresent(UUID.self, forKey: .key)
        protocolVersion = try? container.decode(Int.self, forKey: .protocolVersion)
    }
}

nonisolated enum ServerFrame: Codable, Sendable {
    case reply(id: UInt32, reply: HostReply)
    case event(HostEvent)

    private enum CodingKeys: String, CodingKey {
        case id, reply, event
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let id = try container.decodeIfPresent(UInt32.self, forKey: .id) {
            self = .reply(id: id, reply: (try? container.decode(HostReply.self, forKey: .reply)) ?? .unknown)
        } else {
            self = .event((try? container.decode(HostEvent.self, forKey: .event)) ?? .unknown)
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .reply(let id, let reply):
            try container.encode(id, forKey: .id)
            try container.encode(reply, forKey: .reply)
        case .event(let event):
            try container.encode(event, forKey: .event)
        }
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
