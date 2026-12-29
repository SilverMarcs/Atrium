import CoreGraphics
import Foundation

/// What only this Mac's own app may ask of its host. None of it is part of
/// the protocol phones and other Macs speak.
nonisolated enum MacRequest: Codable, Sendable {
    /// Diffs came to the front on this Mac, or left it.
    case presence(isInFront: Bool)
    case setSettings(HostSettings)
    /// Pairs ChatGPT, for its sealed request, and replies `.url` where the browser goes on.
    case approveAgent(sealedRequest: String, access: AgentAccess)
    /// The installed CLI of a provider, and the latest one.
    case readCLI(AgentProvider)
    case latestCLI(AgentProvider)
    case updateCLI(AgentProvider)
    /// Reads or changes `~/.agents` and its links, and replies `.agentFiles`.
    case agentFiles(AgentFilesRequest)
    /// Opens a file in its default app, which macOS lets only an app that can read it do.
    case openFile(path: String)
    /// Restarts the host, with work under way or not.
    case restartHost
    /// Stops every agent, command and recording, then the host.
    case stopEverything
    case browser(BrowserRequest)
    case simulator(SimulatorRequest)
    /// Shows the window of a host installed on its own, which was opened again.
    case showHostSettings
    /// A request this host doesn't know, from a newer app.
    case unknown
}

nonisolated enum MacReply: Codable, Sendable {
    case done
    case failed(String)
    case url(URL)
    case version(String)
    case simulator(SimulatorReply)
    case agentFiles(AgentFiles)
    case unknown
}

nonisolated enum MacEvent: Codable, Sendable {
    case settings(HostSettings)
    case status(HostStatus)
    case browsers([String: BrowserTabsState])
    case browserCursor(tab: UUID, BrowserCursor)
    case simulators(SimulatorsState)
    /// The Dock icon bounces, and gets a badge while Diffs isn't in front.
    case attention
    case clearAttention
    /// Everything was stopped from the menu bar, so Diffs quits too.
    case quit
    case unknown
}

/// What an alert is about.
nonisolated enum AlertTarget: Codable, Sendable, Equatable {
    case task(id: String)
    case command(workspaceID: UUID, commandID: UUID)

    /// As a notification carries it.
    var userInfo: [String: String] {
        switch self {
        case .task(let id): ["threadID": id]
        case .command(let workspaceID, let commandID): ["workspaceID": workspaceID.uuidString, "commandID": commandID.uuidString]
        }
    }

    init?(userInfo: [AnyHashable: Any]) {
        func id(_ key: String) -> UUID? { (userInfo[key] as? String).flatMap(UUID.init(uuidString:)) }
        if let taskID = userInfo["threadID"] as? String {
            self = .task(id: taskID)
        } else if let workspaceID = id("workspaceID"), let commandID = id("commandID") {
            self = .command(workspaceID: workspaceID, commandID: commandID)
        } else {
            return nil
        }
    }

    /// Opens the app at it: `diffs://open?threadID=…`.
    var url: URL? {
        var components = URLComponents()
        components.scheme = "diffs"
        components.host = "open"
        components.queryItems = userInfo.sorted { $0.key < $1.key }.map(URLQueryItem.init)
        return components.url
    }

    init?(url: URL) {
        guard url.scheme == "diffs", url.host() == "open",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        self.init(userInfo: Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first }))
    }
}

/// What this Mac's host does for its agents and clients, as Settings shows
/// and changes it. The host keeps it.
nonisolated struct HostSettings: Codable, Sendable, Equatable {
    /// The agents this Mac runs can hand work to other sessions with
    /// Diffs’ session tools. Off by default: it lets agents start other agents.
    var isOrchestratorEnabled = false
    /// Agents can show HTML pages, such as charts and diagrams, in the chat with the `show_page` tool.
    var isVisualizationsEnabled = true
    /// Agents can open and use web pages in their chat's browser tab with the `browser_*` tools.
    var isBrowserEnabled = true
    /// Agents can open and use simulators in tabs of their chat with
    /// the `simulator_*` tools, with Xcode or the Android SDK.
    var isSimulatorEnabled = true
    /// Agents can ask the user for secrets in a private question with the `request_secret` tool.
    var isSecretRequestsEnabled = true
    /// How freely new chats' agents act without asking, unless a chat is
    /// started with its own mode. Full access unless changed.
    var defaultPermissionMode = PermissionMode.fullAccess
    var textGenerationModel = TextGenerationModel.luna
    /// How long swiping a task snoozes it, on this Mac and its companions.
    var defaultSnooze = SnoozeDuration.default
    /// The host has an item in the menu bar, there with Diffs open or not.
    var isShownInMenuBar = true

    init() {}

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = HostSettings()
        isOrchestratorEnabled = container.lenient(.isOrchestratorEnabled, or: defaults.isOrchestratorEnabled)
        isVisualizationsEnabled = container.lenient(.isVisualizationsEnabled, or: defaults.isVisualizationsEnabled)
        isBrowserEnabled = container.lenient(.isBrowserEnabled, or: defaults.isBrowserEnabled)
        isSimulatorEnabled = container.lenient(.isSimulatorEnabled, or: defaults.isSimulatorEnabled)
        isSecretRequestsEnabled = container.lenient(.isSecretRequestsEnabled, or: defaults.isSecretRequestsEnabled)
        defaultPermissionMode = container.lenient(.defaultPermissionMode, or: defaults.defaultPermissionMode)
        textGenerationModel = container.lenient(.textGenerationModel, or: defaults.textGenerationModel)
        defaultSnooze = container.lenient(.defaultSnooze, or: defaults.defaultSnooze)
        isShownInMenuBar = container.lenient(.isShownInMenuBar, or: defaults.isShownInMenuBar)
    }
}

/// Independent of the model running a chat. Provider model IDs can overlap.
nonisolated struct TextGenerationModel: Codable, Hashable, Sendable {
    let provider: AgentProvider
    let model: String

    static let luna = Self(provider: .codex, model: "gpt-6-luna")
}

/// How the background host is doing, for Settings and the toolbar.
nonisolated struct HostStatus: Codable, Sendable, Equatable {
    var version = ""
    /// Agent processes running at lower priority while the CPU is busy.
    var throttledAgentProcesses = 0
    /// A newer copy of Diffs is installed, which the host moves to once nothing would be cut off.
    var isUpdatePending = false
    /// What a restart would end for good, such as a running command.
    var interruptible: [String] = []
    /// What carries on by itself across a restart, such as a Claude turn.
    var resumable: [String] = []
}
