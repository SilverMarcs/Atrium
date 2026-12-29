import AppKit

/// One chat's browser tabs as the app shows them.
nonisolated struct BrowserTabsState: Codable, Sendable, Equatable {
    var tabs: [BrowserTabState] = []
}

/// A browser tab as its toolbar and strip show it. The page itself runs in
/// the host, so it goes on while the app is closed; the app gets its picture.
nonisolated struct BrowserTabState: Codable, Sendable, Equatable, Identifiable {
    /// A question the page asks, which waits for the user.
    struct Dialog: Codable, Sendable, Equatable, Identifiable {
        enum Kind: Codable, Sendable, Equatable {
            case alert
            case confirm
            case prompt(defaultText: String)
            case chooseFiles(multiple: Bool, folders: Bool)
        }

        var id = UUID()
        var kind: Kind
        var message = ""
    }

    var id: UUID
    var isIsolated = false
    var url: URL?
    var title = ""
    var isLoading = false
    var favicon: Data?
    var canGoBack = false
    var canGoForward = false
    var viewport: BrowserViewport?
    var isAgentUsing = false
    var asksBeforeUserInput = false
    var fetchSimulation: String?
    var dialog: Dialog?
    /// Always 0: popups are tabs. Apps up to 1.4.2 can't read a tab without it.
    var popups = 0
    /// The tab whose page opened this one as a popup.
    var opener: UUID?
}

nonisolated enum BrowserRequest: Codable, Sendable {
    /// Opens a tab in a chat, on a page or empty.
    case newTab(id: UUID, taskID: String, url: URL?)
    case close(tab: UUID)
    /// The chat area shows this tab, which its agent takes up when it has none.
    case shown(tab: UUID)
    case open(tab: UUID, typed: String)
    case goBack(tab: UUID)
    case goForward(tab: UUID)
    case reload(tab: UUID)
    case stopLoading(tab: UUID)
    case setViewport(tab: UUID, BrowserViewport?)
    case takeControl(tab: UUID)
    /// Where the app shows the page, or nil once it doesn't.
    case view(tab: UUID, BrowserFrame?)
    case input(tab: UUID, BrowserInput)
    /// Answers the page's question: nil when it was cancelled.
    case answer(tab: UUID, dialog: UUID, text: String?)
    case choose(tab: UUID, dialog: UUID, files: [URL]?)
}

/// The view a page shows in, in screen coordinates, so menus the page opens land on it.
nonisolated struct BrowserFrame: Codable, Sendable, Equatable {
    var rect: CGRect
    var scale: Double
    /// Not so while the window is covered or on another Space, where nobody needs its picture.
    var isVisible: Bool
}

/// The pointer over the page.
nonisolated enum BrowserCursor: String, Codable, Sendable {
    case arrow, pointingHand, text, crosshair, openHand, closedHand, resizeLeftRight, resizeUpDown, notAllowed, contextualMenu
}

/// The user's input on the page's picture, for the page itself.
nonisolated enum BrowserInput: Codable, Sendable {
    /// `location` is from the view's top left, in points.
    struct Mouse: Codable, Sendable {
        var type: UInt
        var location: CGPoint
        var modifiers: UInt
        var clicks: Int
        var button: Int
        var pressure: Float
    }

    struct Key: Codable, Sendable {
        var type: UInt
        var characters: String
        var unmodified: String
        var code: UInt16
        var modifiers: UInt
        var isRepeat: Bool
    }

    /// Something dragged over the page. What it is stays on the system's drag pasteboard.
    struct Drag: Codable, Sendable {
        enum Phase: String, Codable, Sendable { case entered, moved, exited, dropped }

        var phase: Phase
        var location: CGPoint
        var operations: UInt
    }

    case mouse(Mouse)
    case drag(Drag)
    /// A scroll or pinch, as the system event itself with its phases and precision.
    case gesture(Data, location: CGPoint)
    case key(Key)
    /// Text from an input method, dictation or the character viewer, in place
    /// of the last `replacing` characters, as for an accented letter.
    case insertText(String, replacing: Int)
    case setMarkedText(String, selected: Range<Int>)
    case unmarkText
    case edit(Edit)
    case focus(Bool)

    /// A mouse button going down.
    var isPress: Bool {
        guard case .mouse(let mouse) = self else { return false }
        return [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(NSEvent.EventType(rawValue: mouse.type))
    }

    /// A menu's editing action, as the page's own.
    enum Edit: String, Codable, Sendable, CaseIterable {
        case copy, cut, paste, pasteAsPlainText, selectAll, undo, redo, delete

        var selector: Selector {
            switch self {
            case .copy: #selector(NSText.copy(_:))
            case .cut: #selector(NSText.cut(_:))
            case .paste: #selector(NSText.paste(_:))
            case .pasteAsPlainText: #selector(NSTextView.pasteAsPlainText(_:))
            case .selectAll: #selector(NSText.selectAll(_:))
            case .undo: Selector(("undo:"))
            case .redo: Selector(("redo:"))
            case .delete: #selector(NSText.delete(_:))
            }
        }
    }
}
