import Foundation

nonisolated enum HostEvent: Codable, Sendable {
    /// Who this host is: sent first on every connection, and again whenever its
    /// name or icon changes.
    case hello(HostHello)
    case commands(workspaceID: UUID, commands: [WireCommand])
    /// A followed command's output: complete when a client subscribes, then what changed.
    case commandOutput(workspaceID: UUID, commandID: UUID, output: WireCommandOutput)
    /// Invalidate the client's T3 listing when the host filesystem changes.
    case directoryChanged(workspaceID: UUID, path: String)
    /// A followed file changed on the host.
    case fileChanged(workspaceID: UUID, path: String)
    /// An event this client doesn't know, from a newer host.
    case unknown
}

nonisolated struct HostHello: Codable, Sendable, Equatable {
    var hostID: String
    var hostName: String
    var hostIcon: HostIcon
    var homeDirectory: String
}
