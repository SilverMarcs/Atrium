import Foundation

/// T3's direct pairing URL. Diffs adds optional presentation and push metadata
/// beside the token in the fragment, which stays off the HTTP request.
nonisolated struct PairingLink: Equatable, Sendable {
    let hostID: String
    let origin: URL
    let secret: String
    let hostName: String
    let hostIcon: HostIcon
    let pushKey: String?

    var url: URL? {
        var fields = URLComponents()
        fields.queryItems = [
            URLQueryItem(name: "token", value: secret),
            URLQueryItem(name: "environment", value: hostID),
            URLQueryItem(name: "name", value: hostName),
            URLQueryItem(name: "icon", value: hostIcon.rawValue),
            URLQueryItem(name: "push", value: pushKey)
        ]
        var target = URLComponents(url: origin, resolvingAgainstBaseURL: false)
        target?.path = "/pair"
        target?.percentEncodedFragment = fields.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return target?.url
    }

    /// Plain T3 links have no environment hint. Read the public descriptor
    /// before asking T3 to verify the identity and redeem the one-use code.
    func resolved() async throws -> Self {
        guard hostID.isEmpty else { return self }
        struct Descriptor: Decodable { let environmentId: String; let label: String }
        let endpoint = origin.appending(path: ".well-known/t3/environment")
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: endpoint, timeoutInterval: 12))
        guard response.url == endpoint, (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let descriptor = try JSONDecoder().decode(Descriptor.self, from: data)
        guard !descriptor.environmentId.isEmpty, descriptor.environmentId != "local" else { throw URLError(.badServerResponse) }
        return Self(hostID: descriptor.environmentId, origin: origin, secret: secret,
                    hostName: descriptor.label, hostIcon: hostIcon, pushKey: pushKey)
    }
}

extension PairingLink {
    init?(url: URL) {
        guard var target = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        // T3 desktop and hosted QR codes wrap the direct relay address.
        if target.scheme == "t3code", target.host == "pair" {
            guard let link = target.queryItems?.first(where: { $0.name == "pairingUrl" })?.value,
                  let inner = URLComponents(string: link) else { return nil }
            target = inner
        }
        if target.scheme == "https", target.host == "app.t3.codes", target.path == "/pair" {
            guard let host = target.queryItems?.first(where: { $0.name == "host" })?.value,
                  var endpoint = URLComponents(string: host), endpoint.fragment == nil else { return nil }
            endpoint.percentEncodedFragment = target.percentEncodedFragment
            target = endpoint
        }
        guard target.scheme == "https", target.host?.hasSuffix(".t3coderelay.com") == true,
              target.port == nil, target.user == nil, target.password == nil, target.query == nil,
              ["", "/", "/pair"].contains(target.path),
              let fragment = target.percentEncodedFragment,
              let items = URLComponents(string: "?" + fragment.replacingOccurrences(of: "+", with: "%20"))?.queryItems
        else { return nil }
        func item(_ name: String) -> String? { items.first { $0.name == name }?.value }
        target.path = ""
        target.fragment = nil
        guard let origin = target.url, let secret = item("token"), !secret.isEmpty,
              item("environment") != "local" else { return nil }
        self.init(hostID: item("environment") ?? "", origin: origin, secret: secret,
                  hostName: item("name") ?? "Mac", hostIcon: item("icon").flatMap(HostIcon.init(rawValue:)) ?? .default,
                  pushKey: item("push"))
    }
}
