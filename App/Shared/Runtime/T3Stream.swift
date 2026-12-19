import Observation
import WebKit

/// A tab owns the remote session. Its viewer can come and go as the inspector
/// moves between the side of the chat and the main stage.
@MainActor @Observable
final class T3Stream {
    private(set) weak var host: HostClient?
    let threadID: String
    var target: [String: String] = [:]
    var failure: String?
    var needsControl = false
    /// A device's screen as it shows now.
    private(set) var screen: DeviceScreen?
    var opening = false
    private var closed = false
    @ObservationIgnored weak var view: WKWebView?

    init(_ host: HostClient, _ threadID: String) {
        self.host = host
        self.threadID = threadID
    }

    func send(_ method: String, _ fields: [String: String]) async -> HostReply {
        guard let host else { return .failed(message: "Host disconnected.") }
        do { return try await host.request(.stage(method: method, fields: fields)) }
        catch { return .failed(message: error.localizedDescription) }
    }

    func request<T: Decodable>(_ method: String, _ fields: [String: String]) async -> T? {
        failure = nil
        switch await send(method, fields) {
        case .page(let json, _):
            do { return try JSONDecoder().decode(T.self, from: Data(json.utf8)) }
            catch { failure = error.localizedDescription }
        case .failed(let message): failure = message
        default: failure = "Unexpected response from T3 Code."
        }
        return nil
    }

    func navigate(_ url: URL) async {
        if target["tabId"] != nil {
            command(["type": "navigate", "url": url.absoluteString])
        } else if !opening {
            opening = true
            defer { opening = false }
            if let tab: T3Preview = await request("preview.open", ["threadId": threadID, "url": url.absoluteString, "runtime": "server"]) {
                attach(["threadId": threadID, "tabId": tab.tabId])
            }
        }
    }

    func attach(_ session: T3DeviceSession) {
        attach(["threadId": session.threadId, "hostId": session.hostId,
                "deviceId": session.deviceId, "platform": session.platform])
    }

    func open(_ device: T3Device) async -> T3DeviceSession? {
        let fields = ["threadId": threadID, "hostId": device.hostId,
                      "deviceId": device.id, "platform": device.platform]
        guard let session: T3DeviceSession = await request("device.open", fields) else { return nil }
        attach(session)
        return session
    }

    func refreshDevices() async {
        let _: T3DeviceList? = await request("device.list", [:])
    }

    func attach(_ target: [String: String]) {
        self.target = target
        // The user may have closed this tab while T3 was opening it.
        if closed { close() }
    }

    func command(_ input: Any) {
        let name = target["tabId"] == nil ? "T3DeviceStream" : "T3PreviewStream"
        Task { _ = try? await view?.callAsyncJavaScript("\(name).command(input)", arguments: ["input": input], in: nil, contentWorld: .page) }
    }

    /// The device's screen as PNG, turned the way the device is.
    func screenshot() async throws -> Data {
        let image = try await view?.callAsyncJavaScript("return await T3DeviceStream.screenshot()", contentWorld: .page)
        guard let image = image as? String, let png = Data(base64Encoded: image) else { throw CocoaError(.fileReadUnknown) }
        return png
    }

    struct DeviceScreen: Decodable, Equatable {
        /// In pixels, as the device stores it.
        let width: CGFloat
        let height: CGFloat
        /// How far it's turned clockwise.
        let quarterTurns: Int
        let isFoldable: Bool
        /// A foldable shows the screen inside rather than its cover.
        let isInner: Bool
    }

    func show(_ event: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: event) else { return }
        screen = try? JSONDecoder().decode(DeviceScreen.self, from: data)
    }

    func close() {
        closed = true
        guard !target.isEmpty else { return }
        var fields = target
        fields["platform"] = nil
        let method = fields["tabId"] != nil ? "preview.close" : "device.close"
        target = [:]
        Task { _ = await send(method, fields) }
    }
}

extension T3Device {
    /// Unique among every machine's devices.
    var key: String { Self.key(hostId, id) }

    static func key(_ host: String, _ id: String) -> String { host + "/" + id }

    var symbol: String {
        if name.contains("iPad") { return "ipad" }
        return name.contains("Duo") && platform == "ios" ? "iphone.duo" : "iphone"
    }
}
