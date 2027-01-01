extension HostConnections {
    /// Adds a host that plays sample chats, until it's forgotten or Diffs quits.
    @discardableResult
    func startDemo() -> HostClient {
        if let demo { return demo }
        let host = DemoHost.client()
        add(host)
        return host
    }
}
