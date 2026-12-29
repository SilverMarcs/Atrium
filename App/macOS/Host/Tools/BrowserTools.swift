import AppKit

/// The tools that drive a chat's own browser, for the agents this Mac runs:
/// the agent drives one of its chat's tabs, which the user can watch in the chat area.
/// Agents read pages as text outlines with element refs and act with real
/// clicks and keys; pictures come only when they ask.
@MainActor
struct BrowserTools {
    typealias Tool = ToolServer.Tool
    typealias ToolCall = ToolServer.ToolCall
    typealias Failure = ToolServer.Failure
    typealias Reply = ToolServer.Reply

    let browsers: AgentBrowsers

    private static let devices = AgentBrowser.Device.allCases.map(\.rawValue)
    /// The longest a wait lasts, so its reply and snapshot beat agents' 60 s request timeout.
    static let longestWait = 50

    var tools: [Tool] {
        [
            Tool(
                name: "browser_open",
                description: """
                    Opens a page in your chat's browser, as a tab the user can look at, and returns its snapshot. \
                    Use the browser_* tools for web work and browsing, not computer use or another browser, unless the user \
                    names one.
                    """,
                properties: [
                    "url": ToolSchema.string("Such as https://example.com, localhost:3000 or a file path."),
                    "isolated": ToolSchema.boolean("Use the signed-in session by default. Set true only to start a fresh signed-out tab."),
                    "device": ToolSchema.choice(Self.devices, "Leave out to keep the current size, which fills the user's view unless set."),
                ],
                required: ["url"], audience: .localAgents, alwaysLoads: true, reply: open
            ),
            Tool(
                name: "browser_snapshot",
                description: """
                    Reads the page as a text outline: one element per line with a ref, such as e12, for each you can act \
                    on, after the console errors, failed requests and downloads since you last looked. Refs last until \
                    the next snapshot or action.
                    """,
                properties: [
                    "scope": ToolSchema.choice(["page", "viewport"], "Default page."),
                    "screenshot": ToolSchema.choice(["viewport", "page", "element"],
                                                    "Also return a PNG, saved to a file too. Only when how it looks matters."),
                    "ref": ToolSchema.string("For an element screenshot."),
                ],
                audience: .localAgents, reply: snapshot
            ),
            Tool(
                name: "browser_act",
                description: """
                    Acts on the page with real mouse and keyboard events, waits for it to settle, and returns a snapshot. \
                    Target an element by ref or selector, or a point by x and y. scroll with no delta scrolls the element \
                    into view. In an inactive window hover may only fire page events. A popup the page opens, such as a \
                    sign-in, becomes the page you act on until it closes; close does that early. `steps` runs several \
                    actions, all using refs from the snapshot before, and stops at the first that fails.
                    """,
                properties: [
                    "action": ToolSchema.choice(["click", "double_click", "right_click", "hover", "type", "press", "select", "scroll",
                                                 "drag", "upload", "back", "forward", "reload", "close"]),
                    "steps": ["type": "array", "items": ["type": "object"], "maxItems": 30,
                              "description": "Actions to run in order instead of one, each an object with action and its fields."],
                    "ref": ToolSchema.string(),
                    "selector": ToolSchema.string(
                        "CSS, as document.querySelector takes it. Playwright syntax such as :has-text() or >> fails; to pick by text, use a ref."),
                    "x": ToolSchema.number("CSS pixels in the visible page."),
                    "y": ToolSchema.number(),
                    "to_ref": ToolSchema.string("For drag."),
                    "to_selector": ToolSchema.string("For drag. CSS."),
                    "text": ToolSchema.string("For type."),
                    "clear": ToolSchema.boolean("For type: replace the field's text."),
                    "submit": ToolSchema.boolean("For type: press Enter after."),
                    "key": ToolSchema.string("For press: such as Enter, ArrowDown or a character."),
                    "modifiers": ["type": "array", "items": ToolSchema.choice(["Alt", "Control", "Meta", "Shift"]),
                                  "description": "For click and press. Meta is Command."],
                    "values": ToolSchema.strings("For select: by value or label."),
                    "files": ToolSchema.strings("For upload: absolute paths, through a file input or the button that opens one."),
                    "click_count": ToolSchema.integer("1 to 3."),
                    "delta_x": ToolSchema.number(),
                    "delta_y": ToolSchema.number(),
                    "dialog": ToolSchema.choice(["accept", "dismiss"], "For dialogs the action opens. Default accept."),
                    "prompt_text": ToolSchema.string(),
                    "snapshot": ToolSchema.choice(["viewport", "page", "none"], "Default viewport; none: only the URL and new logs."),
                ],
                audience: .localAgents, reply: act
            ),
            Tool(
                name: "browser_wait_for",
                description: "Waits until the page meets every condition given, then returns a snapshot.",
                properties: [
                    "text": ToolSchema.string(),
                    "text_gone": ToolSchema.string(),
                    "selector": ToolSchema.string("CSS, visible."),
                    "selector_gone": ToolSchema.string("CSS, gone or hidden."),
                    "url_contains": ToolSchema.string(),
                    "timeout_seconds": ToolSchema.number("Default 10, at most \(Self.longestWait); call again to wait longer."),
                ],
                audience: .localAgents, reply: waitFor
            ),
            Tool(
                name: "browser_logs",
                description: "Reads the page's console or network log, new since you last read it.",
                properties: [
                    "kind": ToolSchema.choice(["console", "network"], "Default console."),
                    "all": ToolSchema.boolean("Everything kept (the latest 300)."),
                    "problems_only": ToolSchema.boolean(),
                    "request": ToolSchema.string("A request ID, to read it in full with its bodies."),
                ],
                audience: .localAgents, reply: logs
            ),
            Tool(
                name: "browser_network",
                description: """
                    Test loading and error states for matching fetch calls in the current main document. \
                    One rule until cleared, navigation or turn end. Delay sends the real request. Fail and respond skip it. \
                    Does not intercept XHR, workers, frames or navigation.
                    """,
                properties: [
                    "action": ToolSchema.choice(["delay", "fail", "respond", "clear"]),
                    "url_contains": ToolSchema.string("Required except for clear."),
                    "method": ToolSchema.string("Optional HTTP method."),
                    "delay_ms": ToolSchema.integer("For delay, 1 to 30000."),
                    "status": ToolSchema.integer("For respond, 200 to 599."),
                    "body": ToolSchema.string("Optional JSON response text."),
                ],
                required: ["action"], audience: .localAgents, run: network
            ),
            Tool(
                name: "browser_evaluate",
                description: "Runs JavaScript in the page as an async function body; `return` a JSON value (up to 64 KB) to read it.",
                properties: ["script": ToolSchema.string()],
                required: ["script"], audience: .localAgents, reply: evaluate
            ),
            Tool(
                name: "browser_viewport",
                description: """
                    Sets the size the browser lays pages out at. A phone or tablet also gets its user agent, and the \
                    page reloads. laptop and desktop set only a least width: the height follows the user's view, and \
                    landscape doesn't apply.
                    """,
                properties: [
                    "device": ToolSchema.choice(Self.devices),
                    "landscape": ToolSchema.boolean(),
                    "width": ToolSchema.number("CSS pixels, instead of a device."),
                    "height": ToolSchema.number(),
                    "reset": ToolSchema.boolean("Fill the view again."),
                ],
                audience: .localAgents, reply: setViewport
            ),
            Tool(
                name: "browser_record",
                description: """
                    Records your chat's browser tab as a video, at about 10 frames a second, until you stop it, for at \
                    most \(AgentRecordings.limitMinutes) minutes. Stopping returns the MP4's path, for show_media.
                    """,
                properties: ["action": ToolSchema.choice(["start", "stop"])],
                required: ["action"], audience: .localAgents, run: record
            ),
        ]
    }

    // MARK: - Tools

    private func open(_ call: ToolCall) async throws -> Reply {
        let caller = try call.requiredCaller()
        guard let url = AgentBrowser.url(from: try call.required("url")) else { throw Failure("Give an http, https or file address.") }
        let device = try device(call)
        let isolated = call.bool("isolated") ?? false
        if let current = browsers.tabs(for: caller)?.agentTab {
            if current.userTookControl { throw Failure(AgentBrowser.userTookControlReply) }
            if (isolated || current.isolated), browsers.recordings[caller]?.isRecording == true {
                throw Failure("Stop the browser recording before changing sessions.")
            }
        }
        let browser = try usable(browsers.agentBrowserOpening(for: caller, isolated: isolated), by: caller)
        if let device { await browser.setViewport(device.viewport()) }
        try await acting(browser, call) {
            let loaded = ContinuousClock.now + AgentBrowser.loadTimeout
            try await browser.open(url, loadingUntil: loaded)
            await browser.settle(loadingUntil: loaded)
        }
        return Reply(text: try await current(after: browser, call).snapshot(viewportOnly: false))
    }

    private func snapshot(_ call: ToolCall) async throws -> Reply {
        let browser = try browser(for: call)
        let viewportOnly = call.string("scope") == "viewport"
        let area: AgentBrowser.ScreenshotArea
        switch call.string("screenshot") {
        case nil: return Reply(text: try await browser.snapshot(viewportOnly: viewportOnly))
        case "page": area = .page
        case "element":
            guard let ref = call.string("ref") else { throw Failure("An element screenshot needs ref.") }
            area = .element(ref)
        default: area = .viewport
        }
        // Resolve refs before a fresh outline renumbers them, possibly in a different scope.
        let png = try await browser.screenshot(area)
        let text = try await browser.snapshot(viewportOnly: viewportOnly)
        let file = try AgentRecordings.save(png)
        return Reply(text: text + "\n\nScreenshot saved to \(file.path(percentEncoded: false))", png: png)
    }

    private func act(_ call: ToolCall) async throws -> Reply {
        var browser = try browser(for: call)
        var notes: [String] = []
        if let steps = call.arguments["steps"] {
            guard let steps = steps as? [[String: Any]], !steps.isEmpty else { throw Failure("Give steps as a list of actions, each an object with action and its fields.") }
            guard steps.count <= 30 else { throw Failure("A batch takes at most 30 steps.") }
            // Refs from the snapshot before the batch serve every step, as only a snapshot replaces them.
            for (index, step) in steps.enumerated() {
                if index > 0 { browser = await current(after: browser, call) }
                if browser.userTookControl { throw Failure(AgentBrowser.userTookControlReply) }
                // A step answers dialogs as the batch does, unless it says otherwise.
                let stepCall = ToolCall(arguments: step.merging(call.arguments.filter { ["dialog", "prompt_text"].contains($0.key) }) { own, _ in own },
                                        credential: call.credential, caller: call.caller)
                do {
                    if let note = try await acting(browser, stepCall, { try await perform(try stepCall.required("action"), stepCall, on: browser) }) {
                        notes.append("Step \(index + 1): \(note)")
                    }
                } catch {
                    let reason = (error as? Failure)?.message ?? error.localizedDescription
                    let done = index == 0 ? "No step ran" : index == 1 ? "Step 1 ran" : "Steps 1–\(index) ran"
                    let after = (try? await browser.snapshot(viewportOnly: true)) ?? browser.status()
                    throw Failure((notes + ["\(done); step \(index + 1) stopped the batch: \(reason)", after]).joined(separator: "\n\n"))
                }
            }
        } else {
            let action = try call.required("action")
            if let note = try await acting(browser, call, { try await perform(action, call, on: browser) }) { notes.append(note) }
        }
        browser = await current(after: browser, call)
        let after: String
        switch call.string("snapshot") {
        case "page": after = try await browser.snapshot(viewportOnly: false)
        case "none": after = browser.status() + browser.news()
        default: after = try await browser.snapshot(viewportOnly: true)
        }
        return Reply(text: (notes + [after]).joined(separator: "\n\n"))
    }

    private func waitFor(_ call: ToolCall) async throws -> Reply {
        var browser = try browser(for: call)
        let condition = AgentBrowser.Condition(
            text: call.string("text"), textGone: call.string("text_gone"), selector: call.string("selector"),
            selectorGone: call.string("selector_gone"), urlContains: call.string("url_contains"))
        let seconds = min(max(call.double("timeout_seconds") ?? 10, 0.5), Double(Self.longestWait))
        let deadline = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
        while true {
            try await browser.wait(for: condition, seconds: seconds, until: deadline)
            let next = await current(after: browser, call)
            if next === browser { break }
            browser = next
        }
        if browser.isClosed {
            throw Failure("The page closed; open one with browser_open.")
        }
        return Reply(text: try await browser.snapshot(viewportOnly: true))
    }

    private func logs(_ call: ToolCall) async throws -> Reply {
        let browser = try browser(for: call)
        if let id = call.string("request") {
            guard let text = browser.request(id) else { throw Failure("No request \(id) is kept; read the network log for ids.") }
            return Reply(text: text)
        }
        return Reply(text: browser.logs(network: call.string("kind") == "network", all: call.bool("all") ?? false,
                                        problemsOnly: call.bool("problems_only") ?? false))
    }

    private func network(_ call: ToolCall) async throws -> String {
        let browser = try browser(for: call)
        let action = try call.required("action")
        var rule: [String: Any] = [:]
        var summary: String?
        if action != "clear" {
            let match = try call.required("url_contains")
            let method = call.string("method")?.uppercased() ?? ""
            rule = ["action": action, "match": match, "method": method]
            var detail = action
            switch action {
            case "delay":
                guard let ms = call.int("delay_ms"), (1...30_000).contains(ms) else { throw Failure("Give delay_ms from 1 to 30000.") }
                rule["delay"] = ms
                detail = "delay \(ms) ms"
            case "respond":
                guard let status = call.int("status"), (200...599).contains(status) else { throw Failure("Give status from 200 to 599.") }
                if let body = call.arguments["body"] as? String, !body.isEmpty {
                    guard ![204, 205, 304].contains(status), body.utf8.count <= 64_000 else {
                        throw Failure("Use at most 64 KB of response text and no body for 204, 205 or 304.")
                    }
                    rule["body"] = body
                }
                rule["status"] = status
                detail = "respond \(status)"
            case "fail": break
            default: throw Failure("Use delay, fail, respond or clear.")
            }
            summary = "Fetch simulation active (\(detail)) for \(method.isEmpty ? "any method" : method) matching \(match)."
        }
        try await browser.setFetchRule(rule, summary: summary)
        return summary ?? "Fetch simulation cleared."
    }

    private func evaluate(_ call: ToolCall) async throws -> Reply {
        let browser = try browser(for: call)
        let script = try call.required("script")
        return Reply(text: try await acting(browser, call) { try await browser.evaluate(script) })
    }

    private func setViewport(_ call: ToolCall) async throws -> Reply {
        let browser = try browser(for: call)
        if call.bool("reset") == true {
            await browser.setViewport(nil)
        } else if let device = try device(call) {
            await browser.setViewport(device.viewport(landscape: call.bool("landscape") ?? false))
        } else if let width = call.double("width"), let height = call.double("height"), (100...4000).contains(width), (100...4000).contains(height) {
            await browser.setViewport(AgentBrowser.Viewport(width: width, height: height))
        } else {
            throw Failure("Give a device, width and height (100 to 4000), or reset.")
        }
        return Reply(text: browser.status())
    }

    private func record(_ call: ToolCall) async throws -> String {
        let caller = try call.requiredCaller()
        let recording = browsers.recordings[caller]
        guard try call.required("action") == "start" else {
            guard let recording else {
                throw Failure("You aren't recording. One that stopped as your chat's tabs closed left its movie at the path start gave.")
            }
            guard let movie = await recording.stop() else { throw Failure("The recording caught no frames.") }
            return await AgentRecordings.summary(of: movie)
        }
        if recording?.isRecording == true { throw Failure("You're already recording; stop that first.") }
        let started = try ScreenRecording(try browser(for: call))
        browsers.recordings[caller] = started
        return "Recording to \(started.file.path(percentEncoded: false)). Stop it with action stop."
    }

    // MARK: - Acting

    /// Performs one action; returns a note when it did something other than asked.
    private func perform(_ action: String, _ call: ToolCall, on browser: AgentBrowser) async throws -> String? {
        let ref = call.string("ref"), selector = call.string("selector")
        let hasElement = ref != nil || selector != nil
        let hasPoint = call.double("x") != nil || call.double("y") != nil
        let modifiers = Self.modifiers(call.strings("modifiers"))
        var note: String?
        // Back, forward and reload share one load time with the settle after them.
        let loaded = ContinuousClock.now + AgentBrowser.loadTimeout

        /// The element's middle once it's in view, or the point given.
        func target() async throws -> CGPoint {
            if hasElement {
                let box = try await browser.locate(ref: ref, selector: selector)
                guard box.width > 0, box.height > 0 else {
                    throw Failure("\(ref ?? selector ?? "That element") isn't drawn on the page (hidden or empty); pick another, or use browser_evaluate.")
                }
                if let blocked = box.blocked { throw Failure("\(ref ?? selector ?? "That element") \(blocked).") }
                return box.center
            }
            if let x = call.double("x"), let y = call.double("y") {
                guard (0..<browser.cssSize.width).contains(x), (0..<browser.cssSize.height).contains(y) else {
                    throw Failure("The point is outside the visible page.")
                }
                return CGPoint(x: x, y: y)
            }
            throw Failure("\(action) needs ref, selector, or x and y.")
        }

        switch action {
        case "click", "double_click":
            let count = action == "double_click" ? 2 : min(max(call.int("click_count") ?? 1, 1), 3)
            await browser.click(at: try await target(), count: count, modifiers: modifiers)
        case "right_click":
            guard hasElement else { throw Failure("right_click needs ref or selector.") }
            _ = try await target()
            try await browser.help("contextmenu", ref: ref, selector: selector)
        case "hover":
            if !(await browser.move(to: try await target())) {
                guard hasElement else { throw Failure("The window is inactive. Hover by ref or selector to trigger page events.") }
                try await browser.help("hover", ref: ref, selector: selector)
                note = "Sent hover events only. CSS :hover may be inactive."
            }
        case "type":
            let clear = call.bool("clear") == true
            let text = call.arguments["text"] as? String ?? ""
            guard clear || !text.isEmpty else { throw Failure("type needs text, or clear to empty the field.") }
            if hasElement || hasPoint {
                let point = try await target()
                await browser.click(at: point, count: 1, modifiers: [])
                let focus = hasElement ? "caretToEnd" : "checkFocus"
                try await browser.help(clear ? "selectText" : focus, ref: ref, selector: selector,
                                       arguments: hasElement ? [:] : ["point": ["x": point.x, "y": point.y]])
            } else if clear {
                try await browser.help("selectText", ref: nil, selector: nil)
            }
            if text.isEmpty {
                try await browser.press("Backspace", modifiers: [])
            } else {
                await browser.type(text)
            }
            if call.bool("submit") == true { try await browser.press("Enter", modifiers: []) }
        case "press":
            guard let key = call.arguments["key"] as? String, !key.isEmpty else { throw Failure("press needs a key.") }
            if hasElement || hasPoint { await browser.click(at: try await target(), count: 1, modifiers: []) }
            try await browser.press(key, modifiers: modifiers)
        case "select":
            guard hasElement else { throw Failure("select needs ref or selector.") }
            _ = try await target()
            try await browser.help("select", ref: ref, selector: selector, arguments: ["values": call.strings("values")])
        case "scroll":
            let dx = call.double("delta_x") ?? 0, dy = call.double("delta_y") ?? 0
            if hasElement, dx == 0, dy == 0 {
                _ = try await browser.locate(ref: ref, selector: selector)
            } else {
                let size = browser.cssSize
                let point = hasElement || hasPoint ? try await target() : CGPoint(x: size.width / 2, y: size.height / 2)
                try await browser.scroll(at: point, deltaX: dx, deltaY: dy)
            }
        case "drag":
            guard hasElement, call.string("to_ref") != nil || call.string("to_selector") != nil else {
                throw Failure("drag needs the element (ref or selector) and where to drop it (to_ref or to_selector).")
            }
            _ = try await target()
            try await browser.help("drag", ref: ref, selector: selector,
                                   arguments: ["toRef": call.string("to_ref") ?? NSNull(), "toSelector": call.string("to_selector") ?? NSNull()])
        case "upload":
            let files = call.strings("files").map { URL(filePath: $0) }
            guard !files.isEmpty else { throw Failure("upload needs files.") }
            for file in files where !FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
                throw Failure("There's no file at \(file.path(percentEncoded: false)).")
            }
            guard hasElement else { throw Failure("upload needs the file input, or the button that opens it, by ref or selector.") }
            browser.pendingUploads = files
            defer { browser.pendingUploads = nil }
            if try await browser.help("openFileChooser", ref: ref, selector: selector) != "opened" {
                await browser.click(at: try await target(), count: 1, modifiers: [])
            }
            try? await Task.sleep(for: .milliseconds(300))
            // The file chooser takes the files when it opens.
            if browser.pendingUploads != nil { throw Failure("No file chooser opened; target the file input or the button that opens it.") }
        case "back": try await browser.goBack(loadingUntil: loaded)
        case "forward": try await browser.goForward(loadingUntil: loaded)
        case "reload": try await browser.reload(loadingUntil: loaded)
        case "close":
            guard browser.opener != nil, let close = browser.onClose else { throw Failure("Only a popup closes; this is your chat's own tab.") }
            close()
        default: throw Failure("Unknown action \(action).")
        }
        await browser.settle(loadingUntil: ["back", "forward", "reload"].contains(action) ? loaded : nil)
        return note
    }

    /// Runs an agent's work with the dialogs it opens answered as it asked.
    private func acting<T>(_ browser: AgentBrowser, _ call: ToolCall, _ work: () async throws -> T) async throws -> T {
        // A popup and the page that opened it can each set off the other's.
        let answers = (accept: call.string("dialog") != "dismiss", text: call.arguments["prompt_text"] as? String)
        browser.agentDialogs = answers
        browser.opener?.agentDialogs = answers
        let tabs = call.caller.flatMap(browsers.tabs(for:))
        defer { for tab in tabs?.tabs ?? [] { tab.agentDialogs = nil } }
        browser.unpinch()
        return try await work()
    }

    private static func modifiers(_ names: [String]) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        for name in names {
            switch name.lowercased() {
            case "alt", "option": flags.insert(.option)
            case "control", "ctrl": flags.insert(.control)
            case "meta", "command", "cmd": flags.insert(.command)
            case "shift": flags.insert(.shift)
            default: break
            }
        }
        return flags
    }

    // MARK: - Helpers

    private func device(_ call: ToolCall) throws -> AgentBrowser.Device? {
        guard let name = call.string("device") else { return nil }
        guard let device = AgentBrowser.Device(rawValue: name) else { throw Failure("Unknown device \(name).") }
        return device
    }

    private func browser(for call: ToolCall) throws -> AgentBrowser {
        let caller = try call.requiredCaller()
        guard let browser = browsers.agentBrowser(for: caller) else {
            throw Failure("Your chat has no page open; open one with browser_open.")
        }
        return try usable(browser, by: caller)
    }

    /// The page the agent is on after what it did to `browser`: a popup that
    /// opened, once it has loaded, or the page that opened one that closed.
    private func current(after browser: AgentBrowser, _ call: ToolCall) async -> AgentBrowser {
        guard let now = call.caller.flatMap(browsers.tabs(for:))?.agentTab, now !== browser else { return browser }
        await now.settle()
        return now
    }

    /// The agent's tab, marked as in its use, unless the user took it this turn.
    private func usable(_ browser: AgentBrowser, by caller: String) throws -> AgentBrowser {
        if browser.userTookControl { throw Failure(AgentBrowser.userTookControlReply) }
        browsers.noteAgentUse(by: caller)
        return browser
    }
}
