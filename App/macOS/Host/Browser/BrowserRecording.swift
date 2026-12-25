import WebKit

extension ScreenRecording {
    convenience init(_ browser: AgentBrowser) throws {
        let file = try AgentRecordings.temporaryFile(in: "Diffs Browser Recordings", extension: "mp4")
        try self.init(file: file, points: browser.webView.bounds.size, limit: AgentRecordings.limit,
                      active: { [weak browser] in browser != nil }) { [weak browser] size in
            guard let browser else { return nil }
            return await Self.snapshot(browser, size: size)
        }
    }

    /// The page as it looks now; nil once its tab has closed, which takes it out of every window.
    private static func snapshot(_ browser: AgentBrowser, size: CGSize) async -> CGImage? {
        guard let window = browser.webView.window else { return nil }
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = false
        // Snapshots at about the video's size rather than the screen's, which is cheaper.
        configuration.snapshotWidth = NSNumber(value: min(size.width / window.backingScaleFactor, browser.webView.bounds.width))
        let image = try? await browser.webView.takeSnapshot(configuration: configuration)
        return image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
}
