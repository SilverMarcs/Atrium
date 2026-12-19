import WebKit

/// T3 stores these preferences in the browser, independently of server
/// settings. Only the selection crosses into Swift. Cookies stay in WebKit.
@MainActor
final class T3ClientPreferences: NSObject, WKScriptMessageHandler {
    static let voiceKey = "t3.voiceChoice"
    private let port: Int

    init(port: Int) { self.port = port }

    static func destination(_ raw: String) -> VoiceDestination? {
        struct Grant: Decodable { let destination: VoiceDestination }
        return try? JSONDecoder().decode(Grant.self, from: Data(raw.utf8)).destination
    }

    func install(in controller: WKUserContentController, preferences: [String: String]) {
        controller.add(self, contentWorld: .defaultClient, name: "preferences")
        guard let url = Bundle.main.url(forResource: "T3Preferences", withExtension: "js"),
              let bridge = try? String(contentsOf: url, encoding: .utf8),
              let json = try? JSONEncoder().encode(preferences) else { return }
        let source = """
        \(bridge)
        T3Preferences.install(\(port), \(String(decoding: json, as: UTF8.self)))
        """
        controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart,
                                               forMainFrameOnly: true, in: .defaultClient))
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        let origin = message.frameInfo.securityOrigin
        guard message.frameInfo.isMainFrame, origin.protocol == "http", origin.host == "127.0.0.1",
              origin.port == port, let values = message.body as? [String: String] else { return }
        if let mode = values["mode"], SendMode(rawValue: mode) != nil {
            UserDefaults.standard.set(mode, forKey: SendMode.key)
        }
        if let wrap = values["wrap"].flatMap(Bool.init) {
            UserDefaults.standard.set(wrap, forKey: EditorWrapLines.key)
        }
        if let layout = values["layout"], ["split", "stacked"].contains(layout) {
            let native: DiffLayout = layout == "split" ? .sideBySide : .unified
            UserDefaults.standard.set(native.rawValue, forKey: DiffLayout.key)
        }
        if let size = values["size"].flatMap(Double.init), (ChatFontSize.min...ChatFontSize.max).contains(size) {
            UserDefaults.standard.set(size, forKey: ChatFontSize.key)
        }
        if let voice = values["voice"], voice.utf8.count < 2048 {
            UserDefaults.standard.set(voice, forKey: Self.voiceKey)
        }
    }
}
