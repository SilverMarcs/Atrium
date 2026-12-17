import WebKit

/// T3 stores these two preferences in the browser, independently of server
/// settings. Only the selection crosses into Swift. Cookies stay in WebKit.
@MainActor
final class T3ClientPreferences: NSObject, WKScriptMessageHandler {
    static let voiceKey = "t3.voiceChoice"
    private let port: Int

    init(port: Int) { self.port = port }

    static func openAIGrant(_ raw: String, environment: String?) -> String? {
        guard let environment, let grant = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
              let destination = grant["destination"] as? [String: Any],
              destination["environmentId"] as? String == environment,
              destination["kind"] as? String == "cloud",
              destination["provider"] as? String == "openai" else { return nil }
        return grant["id"] as? String
    }

    func install(in controller: WKUserContentController) {
        controller.add(self, contentWorld: .defaultClient, name: "preferences")
        let mode = UserDefaults.standard.string(forKey: SendMode.key) ?? T3ComposerDefaults.followUpBehavior.rawValue
        let voice = UserDefaults.standard.string(forKey: Self.voiceKey) ?? "null"
        guard let url = Bundle.main.url(forResource: "T3Preferences", withExtension: "js"),
              let bridge = try? String(contentsOf: url, encoding: .utf8),
              let json = try? JSONEncoder().encode([mode, voice]) else { return }
        let source = """
        \(bridge)
        T3Preferences.install(\(port), ...\(String(decoding: json, as: UTF8.self)))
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
        if let voice = values["voice"], voice.utf8.count < 2048 {
            UserDefaults.standard.set(voice, forKey: Self.voiceKey)
        }
    }
}
