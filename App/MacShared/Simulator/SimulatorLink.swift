import CoreGraphics
import Foundation

/// This Mac's simulators, and the ones each chat shows, as the host has them.
/// The host runs and drives them, so an agent's goes on while the app is
/// closed; the app gets their pictures.
nonisolated struct SimulatorsState: Codable, Sendable, Equatable {
    /// A chat's agent using one of its simulators.
    struct Use: Codable, Sendable, Hashable {
        let taskID: String
        let udid: String
    }

    /// The simulators there are.
    struct Library: Codable, Sendable, Equatable {
        /// Apple simulators and configured Android virtual devices.
        var devices: [SimulatorDevice] = []
        /// Whether either platform is available.
        var isAvailable = true
        var hasAndroidSDK = false
        var androidProblem: String?
        /// Those the host has open, by UDID.
        var open: [String: SimulatorState] = [:]
    }

    /// The simulators each chat shows, by UDID, in the order they joined it.
    var shown: [String: [String]] = [:]
    /// Simulators the chat's agent has used in its current turn.
    var agentUsing: Set<Use> = []
    /// Those the user's input asks before reaching.
    var asksBeforeUserInput: Set<Use> = []
    /// How far each is turned clockwise, in quarter turns, when it's turned.
    /// For apps up to 1.4.3, which drive simulators themselves.
    var quarterTurns: [String: Int] = [:]
    /// Those an agent is recording.
    var recording: Set<String> = []
    /// Nil from a host up to 1.4.3, which leaves simulators to the app.
    var library: Library?
}

/// A simulator as listed.
nonisolated struct SimulatorDevice: Codable, Identifiable, Hashable, Sendable {
    enum State: Int, Codable, Sendable {
        case creating, shutdown, booting, booted, shuttingDown

        var title: String {
            switch self {
            case .creating: "Creating"
            case .shutdown: "Shut Down"
            case .booting: "Booting"
            case .booted: "Booted"
            case .shuttingDown: "Shutting Down"
            }
        }
    }

    enum Family: Int, Codable, Sendable {
        case iPhone = 1, iPad = 2, tv = 3, watch = 4, vision = 7, other = 0

        var order: Int {
            switch self {
            case .iPhone: 0
            case .iPad: 1
            case .watch: 2
            case .vision: 3
            case .tv: 4
            case .other: 5
            }
        }

        var symbol: String {
            switch self {
            case .iPhone: "iphone"
            case .iPad: "ipad"
            case .tv: "appletv"
            case .watch: "applewatch"
            case .vision: "visionpro"
            case .other: "rectangle.portrait"
            }
        }
    }

    let udid: String
    let name: String
    /// Such as "iOS 27.0".
    let runtime: String
    var state: State
    let family: Family
    /// Folds, like iPhone Duo, with a screen inside and one on its cover.
    let isFoldable: Bool

    var id: String { udid }
    var isAndroid: Bool { udid.hasPrefix("android:") }
    /// Its family's symbol, or a foldable's own.
    var symbol: String { isFoldable ? "iphone.duo" : family.symbol }
}

/// A simulator the host has open, as its tab shows it.
nonisolated struct SimulatorState: Codable, Sendable, Equatable {
    var device: SimulatorDevice
    /// The size in points of the screen that shows, upright.
    var pointSize: CGSize
    /// How far the screen as stored is drawn turned clockwise, in quarter turns.
    var screenTurns = 0
    /// A foldable shows its inner screen, lit while it's open, rather than its cover.
    var showsInnerScreen = false
    /// Whether Diffs is booting or shutting it down.
    var isChangingPower = false
    /// Booted, with its home screen still on the way.
    var isStarting = false
    var isOpening = false
    var isRecording = false
    /// Android's picture is still on the way, or can't come.
    var isConnecting = false
    var problem: String?

    var isBooted: Bool { device.state == .booted }

    /// How a foldable is folded, going by which of its screens is lit.
    var foldPose: SimulatorFoldPose? {
        device.isFoldable ? showsInnerScreen ? .open : .closed : nil
    }
}

/// How a foldable device is folded, as Device Hub's poses set its hinge.
nonisolated enum SimulatorFoldPose: String, Codable, Sendable, CaseIterable {
    case closed, open

    var degrees: Double { self == .closed ? 0 : 180 }
    var title: String { self == .closed ? "Close" : "Open" }
    var symbol: String { self == .closed ? "iphone.duo" : "iphone.duo.open.landscape" }
}

/// The device around a simulator's screen: the case, the screen's rounded
/// shape, and the side buttons, which press the device's own. Everything is
/// in the device's points, upright, with the buttons' room around the case.
/// Its drawings are PDFs, to be sharp at any zoom.
nonisolated struct SimulatorChrome: Codable, Sendable {
    struct Button: Codable, Sendable {
        let frame: CGRect
        let image: Data
        let imageDown: Data?
        let press: SimulatorInputEvent.Button
        let onTop: Bool
    }

    /// The whole drawing, buttons included.
    let size: CGSize
    let body: CGRect
    let screen: CGRect
    let bodyImage: Data
    /// The screen's shape, rounded corners and all, to mask it with.
    let screenMask: Data?
    let screenCornerRadius: CGFloat
    let buttons: [Button]
}

/// The user's input on a simulator's picture. Points are fractions of the
/// screen as the simulator draws it, upright (0,0 top left, 1,1 bottom right),
/// whichever way the device is turned.
nonisolated enum SimulatorInputEvent: Codable, Sendable, Equatable {
    enum Phase: UInt64, Codable, Sendable { case began = 0, moved = 1, ended = 2 }

    /// Hardware buttons, or ones the device's drawing names as HID usages.
    enum Button: Codable, Sendable, Hashable {
        case home, lock, siri, volumeUp, volumeDown
        case usage(page: UInt32, usage: UInt32)
    }

    case touch(Phase, at: CGPoint, second: CGPoint?)
    /// A Mac key code, as `NSEvent.keyCode` gives it.
    case key(UInt16, down: Bool)
    case button(Button, down: Bool)
    /// A tap on a button.
    case press(Button)
}

/// What the user does to a simulator other than touching it.
nonisolated enum SimulatorAction: Codable, Sendable {
    enum Navigation: UInt32, Codable, Sendable { case back = 4, recents = 187 }

    case boot, shutDown
    case rotate(clockwise: Bool)
    case fold(SimulatorFoldPose)
    /// Android's own buttons.
    case navigate(Navigation)
    /// Puts text on the simulator's clipboard; Android's app gets it too.
    case setClipboard(String)
    /// As ⌘V, which may be held in the simulator already.
    case paste(String)
    /// `light` or `dark`.
    case setAppearance(String)
    case open(url: String)
    /// To the Desktop.
    case saveScreenshot
    /// Records to the Desktop, until `SimulatorRequest.stopRecording`.
    case startRecording
    /// Tries again to get Android's picture.
    case reconnect
}

nonisolated enum SimulatorRequest: Codable, Sendable {
    case show(udid: String, taskID: String)
    case makeCurrent(udid: String, taskID: String)
    case close(udid: String, taskID: String)
    case takeControl(SimulatorsState.Use)
    /// An app up to 1.4.3 turned a simulator itself.
    case turned(udid: String, quarterTurns: Int)
    /// Stops a recording, the user's or an agent's, which keeps its movie.
    case stopRecording(udid: String)

    // Hosts up to 1.4.3 know none of these.

    /// Lists the simulators again, and opens the one a tab shows.
    case refresh(udid: String?)
    /// A view of the app shows a simulator, whose pictures come under the
    /// view's ID, or stopped showing it.
    case watch(udid: String, view: UUID)
    case unwatch(view: UUID)
    case input(SimulatorsState.Use, SimulatorInputEvent)
    case act(udid: String, SimulatorAction)
    /// Replies `.chrome`.
    case chrome(udid: String)
    /// Replies `.appearance`.
    case appearance(udid: String)
    /// Whether a project's folders hold an app that runs in a simulator. Replies `.hasApp`.
    case hasApp(folders: [String])
}

nonisolated enum SimulatorReply: Codable, Sendable {
    /// The simulator's own bezel, and a foldable's around its inner screen, when Xcode has them.
    case chrome(SimulatorChrome?, inner: SimulatorChrome?)
    /// `light` or `dark`, when it could be read.
    case appearance(String?)
    case hasApp(Bool)
}
