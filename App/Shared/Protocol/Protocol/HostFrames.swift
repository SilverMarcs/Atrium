import Foundation

nonisolated struct ClientFrame: Codable, Sendable {
    var version = HostProtocol.version
    let id: UInt32
    let request: HostRequest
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
