import Foundation
import Observation

/// A browser tab displays the page and navigation state provided by T3.
@MainActor @Observable
final class BrowserTab: Identifiable {
    let stream: T3Stream
    private(set) var url: URL?
    private(set) var title = ""
    private(set) var isLoading = false
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var device: Device?
    private(set) var landscape = false

    init(_ host: HostClient, _ taskID: String) {
        stream = T3Stream(host, taskID)
    }

    func receive(_ preview: T3Preview) {
        stream.target = ["threadId": preview.threadId, "tabId": preview.tabId]
        if let address = preview.navStatus?.url { url = URL(string: address) }
        title = preview.navStatus?.title ?? ""
        isLoading = preview.navStatus?._tag == "Loading"
        canGoBack = preview.canGoBack ?? false
        canGoForward = preview.canGoForward ?? false
    }

    func open(_ url: URL) {
        self.url = url
        Task { await stream.navigate(url) }
    }

    func open(typed: String) {
        if let url = Self.url(fromTyped: typed) { open(url) }
    }

    static func url(from address: String) -> URL? {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("/") { return URL(filePath: text) }
        let local = text.hasPrefix("localhost") || text.hasPrefix("127.0.0.1") || text.hasPrefix("[::1]")
        let full = text.contains("://") || text.hasPrefix("about:") ? text : (local ? "http://" : "https://") + text
        guard let url = URL(string: full), let scheme = url.scheme?.lowercased(),
              ["http", "https", "file", "about"].contains(scheme) else { return nil }
        return url
    }

    /// What the user typed in an address field: the address it names, or else a web search.
    static func url(fromTyped typed: String) -> URL? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let isAddress = !text.contains(" ") && (text.contains(".") || text.contains(":") || text.hasPrefix("localhost") || text.hasPrefix("/"))
        if isAddress, let url = url(from: text) { return url }
        var search = URLComponents(string: "https://www.google.com/search")
        search?.queryItems = [URLQueryItem(name: "q", value: text)]
        return search?.url
    }

    func setViewport(_ device: Device?, landscape: Bool = false) {
        self.device = device
        self.landscape = landscape
        var setting: [String: Any] = ["_tag": "fill"]
        if let size = device?.size {
            setting = ["_tag": "freeform", "width": Int(landscape ? size.height : size.width),
                       "height": Int(landscape ? size.width : size.height)]
        }
        stream.command(["type": "viewport", "setting": setting] as [String: Any])
    }

    enum Device: String, CaseIterable, Identifiable {
        case iPhoneSE, iPhone, iPhoneProMax, iPadMini, iPad, laptop, desktop

        var id: String { rawValue }

        var title: String {
            switch self {
            case .iPhoneSE: "iPhone SE"
            case .iPhone: "iPhone"
            case .iPhoneProMax: "iPhone Pro Max"
            case .iPadMini: "iPad mini"
            case .iPad: "iPad"
            case .laptop: "Laptop"
            case .desktop: "Desktop"
            }
        }

        var size: CGSize {
            switch self {
            case .iPhoneSE: CGSize(width: 375, height: 667)
            case .iPhone: CGSize(width: 393, height: 852)
            case .iPhoneProMax: CGSize(width: 440, height: 956)
            case .iPadMini: CGSize(width: 744, height: 1133)
            case .iPad: CGSize(width: 820, height: 1180)
            case .laptop: CGSize(width: 1280, height: 800)
            case .desktop: CGSize(width: 1920, height: 1080)
            }
        }

        var symbol: String {
            switch self {
            case .iPhoneSE, .iPhone, .iPhoneProMax: "iphone"
            case .iPadMini, .iPad: "ipad"
            case .laptop: "laptopcomputer"
            case .desktop: "desktopcomputer"
            }
        }
    }
}

@MainActor @Observable
final class BrowserTabs {
    fileprivate(set) var tabs: [BrowserTab] = []

    func close(_ tab: BrowserTab) {
        tabs.removeAll { $0 === tab }
        tab.stream.close()
    }
}

/// Keeps tabs opened by T3 and by the user together in their chat's stage.
@MainActor @Observable
final class AgentBrowsers {
    private var chats: [String: BrowserTabs] = [:]

    func closeSettled(previous: [WireTask]?, current: [WireTask]) {
        guard !chats.isEmpty, let previous else { return }
        let active = Set(current.filter { !$0.isSettled }.map(\.id))
        for task in previous where !task.isSettled && !active.contains(task.id) {
            close(task.id)
        }
    }

    func tabs(for taskID: String) -> BrowserTabs? {
        chats[taskID]
    }

    func newTab(for taskID: String, on host: HostClient) -> BrowserTab {
        let tab = BrowserTab(host, taskID)
        let group = chats[taskID] ?? BrowserTabs()
        group.tabs.append(tab)
        chats[taskID] = group
        return tab
    }

    func receive(_ list: T3Update.PreviewList, on host: HostClient) {
        let active = list.newer.union(list.sessions.map(\.tabId))
        if let group = chats[list.threadId] {
            group.tabs.removeAll { tab in
                guard let id = tab.stream.target["tabId"] else { return false }
                return !active.contains(id)
            }
        }
        for preview in list.sessions where !list.newer.contains(preview.tabId) {
            receive(preview, on: host, fromList: true)
        }
    }

    func receive(_ preview: T3Preview, on host: HostClient, fromList: Bool = false) {
        guard preview.runtime != "desktop" else { return }
        let tabs = tabs(for: preview.threadId)
        let existing = tabs?.tabs.first { $0.stream.target["tabId"] == preview.tabId }
        if preview.closed == true {
            guard let existing else { return }
            existing.stream.target = [:]
            tabs?.close(existing)
            return
        }
        let opening = fromList ? nil : tabs?.tabs.first { $0.stream.opening && $0.stream.target.isEmpty }
        let tab = existing ?? opening ?? newTab(for: preview.threadId, on: host)
        tab.receive(preview)
    }

    func close(_ taskID: String) {
        for tab in chats.removeValue(forKey: taskID)?.tabs ?? [] { tab.stream.close() }
    }
}
