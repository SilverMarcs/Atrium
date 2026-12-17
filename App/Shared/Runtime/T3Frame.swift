import Foundation

/// Multiplex T3 RPC and scoped HTTP alongside Diffs' JSON extension messages on
/// each authenticated Noise channel. Neither route terminates at the relay.
nonisolated enum T3Frame {
    static let open: UInt8 = 1
    static let text: UInt8 = 2
    static let http: UInt8 = 3

    static func matches(_ data: Data) -> Bool {
        data.first == open || data.first == text || data.first == http
    }

    static func encode(_ tag: UInt8, _ payload: String) -> Data {
        var data = Data([tag])
        data.append(contentsOf: payload.utf8)
        return data
    }
}

/// A single request format for the local and paired WebKit clients.
nonisolated struct T3Request<Request: Encodable>: Encodable {
    let id: UUID
    let key: UUID?
    let request: Request
}
