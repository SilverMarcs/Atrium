import AppKit
import SwiftUI

/// One of a chat's simulators in a tab, streamed and driven by T3, and how
/// big it shows there.
@MainActor @Observable
final class SimulatorTab {
    enum Zoom: Equatable {
        /// As big as the tab has room for.
        case fit
        /// Times the device's size in points: 1 is actual size.
        case scale(CGFloat)
    }

    /// Something the user asked of the simulator that failed, for an alert.
    struct Problem {
        let title: String
        let message: String
    }

    let host: HostClient
    /// The chat the tab belongs to, by task ID.
    let taskID: String
    /// Its screen, empty while the device is shut down.
    private(set) var stream: T3Stream
    /// Whether T3 is booting or shutting it down.
    private(set) var isChangingPower = false
    var problem: Problem?
    var zoom = Zoom.fit
    /// How big the device shows now, fitted or not, for zooming from there.
    @ObservationIgnored var shownScale: CGFloat = 1
    /// The device as it was chosen; nil in a tab just opened, until one is.
    private var chosen: T3Device?
    private var bezels: (outer: SimulatorChrome, inner: SimulatorChrome?)?

    init(_ host: HostClient, taskID: String) {
        self.host = host
        self.taskID = taskID
        stream = T3Stream(host, taskID)
    }

    /// The device as T3 last listed it.
    var device: T3Device? {
        chosen.map { chosen in host.devices?.devices.first { $0.key == chosen.key } ?? chosen }
    }

    var isStreaming: Bool { !stream.target.isEmpty }

    /// The bezel around the screen that shows, a foldable's inner one or its cover.
    var chrome: SimulatorChrome {
        if stream.screen?.isInner == true, let inner = bezels?.inner { return inner }
        if stream.screen?.isInner != true, let outer = bezels?.outer { return outer }
        // Another machine's, or an Android device's: its size in points is a guess.
        guard let screen = stream.screen, screen.width > 0, screen.height > 0 else {
            return .plain(screen: CGSize(width: 402, height: 874))
        }
        let scale: CGFloat = min(screen.width, screen.height) > 1500 ? 2 : 3
        return .plain(screen: CGSize(width: screen.width / scale, height: screen.height / scale))
    }

    // MARK: - Zoom

    /// How small and big the device can show.
    static let scales: ClosedRange<CGFloat> = 0.25...4

    static func clamp(_ scale: CGFloat) -> CGFloat {
        min(max(scale, scales.lowerBound), scales.upperBound)
    }

    /// Zooms the device, animating to its new size.
    func zoom(_ zoom: Zoom) {
        withAnimation(.smooth(duration: 0.3)) { self.zoom = zoom }
    }

    func zoomIn() { zoom(.scale(Self.clamp(shownScale * 1.25))) }
    func zoomOut() { zoom(.scale(Self.clamp(shownScale / 1.25))) }

    // MARK: - Opening

    /// Takes in a device T3 already has open in the chat, such as the agent's.
    func attach(_ session: T3DeviceSession, device: T3Device) {
        choose(device)
        stream.attach(["threadId": taskID, "hostId": session.hostId,
                       "deviceId": session.deviceId, "platform": session.platform])
    }

    /// Opens a device in the tab in place of the one it showed, booting it if needed.
    func show(_ device: T3Device) {
        stream.close()
        choose(device)
        open()
    }

    /// Opens the tab's device, which boots it.
    func open() {
        guard let device, !isStreaming else { return }
        let stream = stream
        changePower {
            let request = ["deviceId": device.id, "hostId": device.hostId, "threadId": self.taskID, "platform": device.platform]
            if let session: T3DeviceSession = await stream.request("device.open", request) {
                stream.attach(["threadId": self.taskID, "hostId": session.hostId,
                               "deviceId": session.deviceId, "platform": session.platform])
            } else if stream === self.stream {
                self.report("Couldn’t Open the Simulator", stream.failure)
                stream.failure = nil
            }
        }
    }

    /// Shuts the device down, leaving its tab to boot it from.
    func shutDown() {
        guard let device else { return }
        detach()
        changePower {
            await self.perform("device.shutdown", ["platform": device.platform], failing: "Couldn’t Shut Down")
        }
    }

    /// Lets go of a screen T3 no longer has open, keeping the device.
    func detach() {
        stream = T3Stream(host, taskID)
    }

    /// Takes its device out of the chat, as the tab closes; it keeps running.
    func close() {
        stream.close()
    }

    /// Reads T3's list of devices again.
    func refresh() async {
        let _: T3DeviceList? = await stream.request("device.list", [:])
    }

    private func choose(_ device: T3Device) {
        stream = T3Stream(host, taskID)
        chosen = device
        bezels = host.isLocal ? SimulatorChrome.load(udid: device.id) : nil
    }

    private func changePower(_ work: @escaping () async -> Void) {
        isChangingPower = true
        Task {
            await work()
            isChangingPower = false
        }
    }

    // MARK: - Controls

    func press(_ button: String) { stream.command(["type": "button", "button": button]) }
    /// Presses one of the bezel's buttons, for as long as the user holds it.
    func press(_ button: SimulatorChrome.Button, down: Bool) {
        stream.command(["type": "usage", "page": button.usagePage, "usage": button.usage, "phase": down ? "down" : "up"] as [String: Any])
    }
    func rotate(clockwise: Bool) { stream.command(["type": "rotate", "clockwise": clockwise] as [String: Any]) }
    func fold(to pose: FoldPose) { stream.command(["type": "fold", "pose": pose.rawValue]) }

    /// How a foldable device is folded, by T3's names.
    enum FoldPose: String, CaseIterable {
        case closed, open

        var title: String { self == .closed ? "Close" : "Open" }
        var symbol: String { self == .closed ? "iphone.duo" : "iphone.duo.open.landscape" }
    }

    /// How a foldable is folded, going by which of its screens is lit.
    var foldPose: FoldPose? {
        guard let screen = stream.screen, screen.isFoldable else { return nil }
        return screen.isInner ? .open : .closed
    }

    /// Light or dark, as the simulator is set.
    func appearance() async -> String? {
        guard let device, case .page(let json, _) = await stream.send("device.detail", target(device)) else { return nil }
        return try? JSONDecoder().decode(T3DeviceDetail.self, from: Data(json.utf8)).settings.appearance
    }

    func setAppearance(_ value: String) async {
        await perform("device.action", ["type": "setAppearance", "value": value], failing: "Couldn’t Change the Appearance")
    }

    func open(url: String) async {
        await perform("device.action", ["type": "openUrl", "url": url], failing: "Couldn’t Open the URL")
    }

    /// Saves the screen to the Desktop, named as Simulator names its screenshots.
    func saveScreenshot() async {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let name = "Simulator Screenshot - \(device?.name ?? "Simulator") - \(formatter.string(from: .now)).png"
        do {
            try await stream.screenshot().write(to: .desktopDirectory.appending(path: name.replacing("/", with: "-")))
        } catch {
            report("Couldn’t Save the Screenshot", error.localizedDescription)
        }
    }

    private func target(_ device: T3Device) -> [String: String] {
        ["deviceId": device.id, "hostId": device.hostId]
    }

    private func perform(_ method: String, _ fields: [String: String], failing title: String) async {
        guard let device else { return }
        let reply = await stream.send(method, target(device).merging(fields) { $1 })
        if case .failed(let message) = reply { report(title, message) }
    }

    private func report(_ title: String, _ message: String?) {
        problem = Problem(title: title, message: message ?? "")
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
