import Foundation

/// ChatGPT asking to connect: its OAuth page opens `diffs://agent?request=…`,
/// with a request sealed by the gateway, which only it can read. The host's
/// `AgentGateway` takes it from there once the user approves.
struct AgentConnectionRequest: Identifiable, Equatable {
    let id = UUID()
    let sealed: String

    init?(url: URL) {
        guard PairingLink.accepts(url), url.host == "agent",
              let sealed = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "request" })?.value,
              !sealed.isEmpty else { return nil }
        self.sealed = sealed
    }
}
