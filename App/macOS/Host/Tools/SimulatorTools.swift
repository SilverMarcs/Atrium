import CoreGraphics
import Foundation

/// The tools that show a simulator beside a chat, for the agents this Mac
/// runs: a tab of the chat shows each one its agent opens, live, and
/// the user can use it there too. Agents read the screen as text with
/// element refs and act with real touches and keys, as with the browser
/// tools; other simulator tools work on it too, and the tab shows them.
@MainActor
struct SimulatorTools {
    typealias Tool = ToolServer.Tool
    typealias ToolCall = ToolServer.ToolCall
    typealias Failure = ToolServer.Failure
    typealias Reply = ToolServer.Reply

    let simulators: AgentSimulators

    private static let actions = ["tap", "long_press", "swipe", "pinch", "type", "key", "set_value", "button", "rotate",
                                  "open_url", "launch"]
    private static let udidProperty = ToolSchema.string(
        "A booted simulator: one your chat shows, or one it doesn't, for experiments the user didn't ask to watch. Without it, the one your chat showed last.")

    var tools: [Tool] {
        [
            Tool(
                name: "simulator_list",
                description: "Lists Apple simulators and Android emulators with their IDs (udid) and states, and which ones your chat shows.",
                properties: [:], audience: .localAgents, readsOnly: true, run: list
            ),
            Tool(
                name: "simulator_open",
                description: """
                    Shows a simulator in a tab of your chat, booting it if it's off, where the user watches it live and \
                    can use it; each simulator gets its own tab. Open the simulator you run an app in for the user, as soon as you have its UDID; skip \
                    it for experiments the user didn't ask to watch and pass the UDID to the other simulator_* tools. \
                    Use simulator_list for IDs. Pass Android IDs (android:AVD_Name) unchanged as udid. \
                    Drive simulators with simulator_snapshot and simulator_act, not computer use, unless the user names \
                    another tool.
                    """,
                properties: ["udid": ToolSchema.string("Apple UDID or android:AVD_Name from simulator_list.")],
                required: ["udid"], audience: .localAgents, alwaysLoads: true, reply: open
            ),
            Tool(
                name: "simulator_snapshot",
                description: """
                    Reads the screen as a text outline: the app in front, then one element per line, top to bottom, with \
                    a ref, such as e12, to act on. Refs last until the next snapshot or action.
                    """,
                properties: [
                    "udid": Self.udidProperty,
                    "screenshot": ToolSchema.boolean("Also return a PNG in points, saved to a file too. Only when how it looks matters."),
                ],
                audience: .localAgents, readsOnly: true, reply: snapshot
            ),
            Tool(
                name: "simulator_wait_for",
                description: "Waits for all given conditions on the accessibility screen and returns its snapshot. Use for delayed transitions or results.",
                properties: [
                    "udid": Self.udidProperty,
                    "app": ToolSchema.string("Frontmost app as in the snapshot, a package name on Android."),
                    "text": ToolSchema.string("Part of a label or value."),
                    "text_gone": ToolSchema.string("No longer in a label or value."),
                    "identifier": ToolSchema.string("Exact accessibility identifier."),
                    "identifier_gone": ToolSchema.string("Accessibility identifier no longer on screen."),
                    "timeout_seconds": ToolSchema.number("Default 10, at most \(BrowserTools.longestWait); call again to wait longer."),
                ],
                audience: .localAgents, readsOnly: true, reply: waitFor
            ),
            Tool(
                name: "simulator_act",
                description: """
                    Acts on the screen with real touches and keys, waits for it to settle, and returns a snapshot. Target \
                    an element by ref, which is refused when something else now covers it, or a point by x and y in \
                    points. swipe goes in a direction (up scrolls down) or to to_x and to_y; set_value moves a slider; \
                    type taps ref first when given. `steps` runs several actions, all using refs from the snapshot \
                    before, and stops at the first that fails. Once a step focuses a text field, the keyboard covers \
                    the lower screen and refs there fail: type with submit, or end the steps and act on the new snapshot.
                    """,
                properties: [
                    "action": ToolSchema.choice(Self.actions),
                    "steps": ["type": "array", "items": ["type": "object"], "maxItems": 30,
                              "description": "Actions to run in order instead of one, each an object with action and its fields."],
                    "udid": Self.udidProperty,
                    "ref": ToolSchema.string(),
                    "x": ToolSchema.number("Points from the screen's left, as it's turned now."),
                    "y": ToolSchema.number(),
                    "to_x": ToolSchema.number("For swipe."),
                    "to_y": ToolSchema.number(),
                    "direction": ToolSchema.choice(["up", "down", "left", "right"], "For swipe; left or right for rotate."),
                    "fingers": ToolSchema.integer("For swipe: 1 or 2."),
                    "scale": ToolSchema.number("For pinch: 2 spreads to zoom in, 0.5 pinches to zoom out."),
                    "duration": ToolSchema.number("Seconds, for long_press, swipe and pinch."),
                    "value": ToolSchema.number("For set_value: 0 to 100."),
                    "text": ToolSchema.string("For type; text a US keyboard can't type is pasted."),
                    "submit": ToolSchema.boolean("For type: press Return after."),
                    "key": ToolSchema.string("For key: return, escape, delete, tab, space, an arrow, or a character."),
                    "modifiers": ["type": "array", "items": ToolSchema.choice(["command", "shift", "option", "control"]),
                                  "description": "For key."],
                    "button": ToolSchema.choice(SimulatorInput.Button.named.keys.sorted() + ["back", "recents"], "Back and Recents are Android only. Siri is Apple only."),
                    "url": ToolSchema.string("For open_url: a web address or deep link."),
                    "bundle_id": ToolSchema.string("For launch, the Apple bundle ID or Android package name."),
                    "snapshot": ToolSchema.boolean("Default true."),
                    "screenshot": ToolSchema.boolean("Also return a PNG."),
                ],
                audience: .localAgents, reply: act
            ),
            Tool(
                name: "simulator_record",
                description: """
                    Records a simulator's screen as a video until you stop it, for at most \
                    \(AgentRecordings.limitMinutes) minutes. Stopping returns a 720p MP4's path, for show_media.
                    """,
                properties: ["action": ToolSchema.choice(["start", "stop"]), "udid": Self.udidProperty],
                required: ["action"], audience: .localAgents, run: record
            ),
            Tool(
                name: "simulator_close",
                description: "Takes a simulator out of your chat, closing its tab. It keeps running unless you shut it down.",
                properties: ["udid": ToolSchema.string("Without it, the one your chat showed last."), "shutdown": ToolSchema.boolean()],
                audience: .localAgents, run: close
            ),
        ]
    }

    // MARK: - Tools

    private func list(_ call: ToolCall) async throws -> String {
        await simulators.refreshDevices()
        let shown = call.caller.flatMap { simulators.shown[$0] } ?? []
        var lines = simulators.devices.map { device in
            "- \(device.name) (\(device.runtime)), \(device.state.title.lowercased()): \(device.udid)"
                + (shown.contains(device.udid) ? " ← your chat shows this one" : "")
        }
        if let problem = simulators.androidProblem { lines.append("Android: " + problem) }
        else if !simulators.devices.contains(where: \.isAndroid) {
            lines.append(AndroidSDK.installed == nil ? "Android SDK not found." : "No Android AVDs. Create one in Android Studio’s Device Manager.")
        }
        return lines.joined(separator: "\n")
    }

    private func open(_ call: ToolCall) async throws -> Reply {
        let caller = try call.requiredCaller()
        let udid = try await resolve(call.required("udid"))
        try simulators.noteAgentUse(of: udid, by: caller)
        guard let session = simulators.show(udid, in: caller) else {
            throw Failure("No simulator has UDID \(udid); simulator_list lists them.")
        }
        if session.device.state == .shutdown {
            do { try await session.boot() } catch { throw Failure("\(session.device.name) didn't boot: \(error.localizedDescription)") }
        }
        await simulators.refreshDevices()
        if let android = session.android {
            session.screen.watch()
            _ = try await android.ready()
        } else {
            session.appleInput?.prepare()
            session.prepareReading()
        }
        let size = session.turnedPointSize
        return Reply(text: """
            Your chat shows \(session.device.name) in a tab (\(session.device.runtime), \(session.device.state.title.lowercased()), \
            UDID \(udid)\(session.device.connection.map { ", ADB " + $0.serial } ?? "")). Its screen is \(Int(size.width))×\(Int(size.height)) points. Read it with simulator_snapshot.
            """)
    }

    private func snapshot(_ call: ToolCall) async throws -> Reply {
        let session = try await bootedSession(call)
        return try await reply(for: session, outline: true, screenshot: call.bool("screenshot") == true)
    }

    private func waitFor(_ call: ToolCall) async throws -> Reply {
        let app = call.string("app"), text = call.string("text"), gone = call.string("text_gone")
        let id = call.string("identifier"), idGone = call.string("identifier_gone")
        guard app != nil || text != nil || gone != nil || id != nil || idGone != nil else {
            throw Failure("Give app, text, text_gone, identifier or identifier_gone.")
        }
        let session = try await bootedSession(call)
        let viewer = session.device.isAndroid ? session.screen.addViewer {} : nil
        defer { if let viewer { session.screen.removeViewer(viewer) } }
        let seconds = min(max(call.double("timeout_seconds") ?? 10, 0.5), Double(BrowserTools.longestWait))
        let deadline = Date().addingTimeInterval(seconds)
        var last: SimulatorSession.Outline?
        var problem = ""
        repeat {
            try Task.checkCancellation()
            if let caller = call.caller { try simulators.noteAgentUse(of: session.udid, by: caller) }
            guard session.isBooted else { throw Failure("The simulator shut down.") }
            do {
                let outline = try await session.readOutline(deadline: deadline)
                guard Date() < deadline else { break }
                last = outline
                let elements = outline.refs.values
                func hasText(_ value: String) -> Bool {
                    elements.contains { $0.label?.contains(value) == true || $0.value?.contains(value) == true }
                }
                func hasID(_ value: String) -> Bool { elements.contains { $0.identifier == value } }
                // iOS can expose just the status bar while the next app loads.
                if (app == nil || app == outline.app),
                   ((gone == nil && idGone == nil) || elements.contains(where: \.belowStatusBar)),
                   text.map(hasText) != false, gone.map(hasText) != true,
                   id.map(hasID) != false, idGone.map(hasID) != true {
                    return Reply(text: session.publish(outline))
                }
            } catch { problem = error.localizedDescription }
            let remaining = deadline.timeIntervalSinceNow
            if remaining > 0 { try await Task.sleep(for: .seconds(min(remaining, 0.15))) }
        } while Date() < deadline
        throw Failure("Timed out after \(seconds) s waiting.\n\n" + (last.map(session.publish) ?? problem))
    }

    private func act(_ call: ToolCall) async throws -> Reply {
        let session = try await bootedSession(call)
        // Android input shares the video connection. Keep it alive for the
        // entire batch, even if the tab is hidden past the idle timeout.
        let viewer = session.device.isAndroid ? session.screen.addViewer {} : nil
        defer { if let viewer { session.screen.removeViewer(viewer) } }
        if session.android == nil { session.screen.watch() }

        let stream = session.android?.stream
        func checkConnection() throws {
            guard let android = session.android else { return }
            guard let stream, stream === android.stream, !stream.closed else {
                throw Failure("Android disconnected. Check the screen before repeating the action.")
            }
        }
        func perform(_ step: ToolCall) async throws -> String? {
            if let caller = call.caller { try simulators.noteAgentUse(of: session.udid, by: caller) }
            try checkConnection()
            let note = try await self.perform(step, on: session)
            try checkConnection()
            return note
        }

        func settle(after action: String?) async {
            switch action {
            case "open_url", "launch": break // Already settled while showing launch progress.
            case "rotate", "type": await session.screen.waitUntilStill(minimum: .milliseconds(700))
            default: await session.screen.waitUntilStill()
            }
        }
        var notes: [String] = []
        if let steps = call.arguments["steps"] as? [[String: Any]], !steps.isEmpty {
            guard steps.count <= 30 else { throw Failure("A batch takes at most 30 steps.") }
            // Refs from the snapshot before the batch serve every step; checks catch any that moved.
            for (index, step) in steps.enumerated() {
                do {
                    let note = try await perform(ToolCall(arguments: step, credential: call.credential, caller: call.caller))
                    if let note { notes.append("Step \(index + 1): \(note)") }
                } catch {
                    session.lastOutline = nil
                    let done = index == 0 ? "No step ran" : index == 1 ? "Step 1 ran" : "Steps 1–\(index) ran"
                    let after = try? await session.outline()
                    throw Failure("\(done); step \(index + 1) stopped the batch: \(error.localizedDescription)" + (after.map { "\n\n" + $0 } ?? ""))
                }
                if index < steps.count - 1 { await settle(after: step["action"] as? String) }
            }
        } else if let note = try await perform(call) {
            notes.append(note)
        }
        // Refs name what was on screen before; the action may have moved it.
        session.lastOutline = nil

        let outline = call.bool("snapshot") ?? true
        let screenshot = call.bool("screenshot") == true
        guard outline || screenshot else { return Reply(text: (notes + ["Done."]).joined(separator: "\n")) }
        // Lets the screen settle: animations, keyboards, loads.
        let lastStep = (call.arguments["steps"] as? [[String: Any]])?.last
        await settle(after: lastStep?["action"] as? String ?? call.string("action"))
        var result: Reply
        do {
            result = try await reply(for: session, outline: outline, screenshot: screenshot)
        } catch where session.android != nil && !Task.isCancelled {
            return Reply(text: (notes + ["Action sent. Couldn't read the result. Use simulator_snapshot before repeating it."]).joined(separator: "\n"))
        }
        if !notes.isEmpty { result.text = notes.joined(separator: "\n") + "\n\n" + result.text }
        return result
    }

    /// Performs one action; returns a note when there's more to say than the snapshot shows.
    private func perform(_ call: ToolCall, on session: SimulatorSession) async throws -> String? {
        let action = try call.required("action")
        let size = session.turnedPointSize
        let middle = CGPoint(x: size.width / 2, y: size.height / 2)

        /// The element's middle or the point given, in points.
        func target() async throws -> CGPoint? {
            if let ref = call.string("ref") {
                let point = try await session.point(ref: ref)
                // Android re-reads the screen to validate refs. Control can
                // change hands while that read is in flight.
                if let caller = call.caller { try simulators.noteAgentUse(of: session.udid, by: caller) }
                return point
            }
            guard let x = call.double("x"), let y = call.double("y") else { return nil }
            guard (0...size.width).contains(x), (0...size.height).contains(y) else {
                throw Failure("(\(x), \(y)) is off the screen, which is \(Int(size.width))×\(Int(size.height)) points.")
            }
            return CGPoint(x: x, y: y)
        }

        switch action {
        case "tap", "long_press":
            guard let point = try await target() else { throw Failure("\(action) needs ref, or x and y.") }
            try await session.tap(at: point, hold: action == "tap" ? 0.06 : min(max(call.double("duration") ?? 0.8, 0.3), 10))
        case "swipe":
            let start = try await target() ?? middle
            let end: CGPoint
            if let x = call.double("to_x"), let y = call.double("to_y") {
                end = CGPoint(x: x, y: y)
            } else {
                // Most of the way across the screen, staying on it.
                let reach = (call.string("direction") == "left" || call.string("direction") == "right" ? size.width : size.height) * 0.6
                switch call.string("direction") {
                case "up": end = CGPoint(x: start.x, y: max(start.y - reach, 4))
                case "down": end = CGPoint(x: start.x, y: min(start.y + reach, size.height - 4))
                case "left": end = CGPoint(x: max(start.x - reach, 4), y: start.y)
                case "right": end = CGPoint(x: min(start.x + reach, size.width - 4), y: start.y)
                default: throw Failure("swipe needs a direction, or to_x and to_y.")
                }
            }
            try await session.drag(from: start, to: end, fingers: call.int("fingers") == 2 ? 2 : 1, duration: call.double("duration") ?? 0.3)
        case "pinch":
            try await session.pinch(around: try await target() ?? middle, scale: call.double("scale") ?? 2,
                                    duration: call.double("duration") ?? 0.5)
        case "set_value":
            guard let ref = call.string("ref") else { throw Failure("set_value needs the slider's ref.") }
            guard let percent = call.double("value"), (0...100).contains(percent) else { throw Failure("set_value needs a value from 0 to 100.") }
            if session.android != nil {
                let slider = try session.element(ref: ref)
                guard slider.role == "Slider" else { throw Failure("set_value needs a slider.") }
                guard let center = try await target() else { throw Failure("No slider found.") }
                try await session.tap(at: CGPoint(x: slider.frame.minX + slider.frame.width * percent / 100, y: center.y))
                return "Tapped \(ref) at \(Int(percent))% of its width. Android doesn't report the exact value."
            }
            let landed = try await session.setSlider(try session.element(ref: ref), to: percent)
            return "\(ref) reads \(Int(landed.rounded()))%" + (abs(landed - percent) > 0.5 ? ", the nearest step." : ".")
        case "type":
            guard let text = call.arguments["text"] as? String, !text.isEmpty else { throw Failure("type needs text.") }
            if let point = try await target() {
                try await session.tap(at: point)
                // Lets the field take focus and its keyboard come up.
                try await Task.sleep(for: .milliseconds(400))
            }
            if let caller = call.caller { try simulators.noteAgentUse(of: session.udid, by: caller) }
            try await session.type(text, submit: call.bool("submit") == true)
        case "key":
            let key = try call.required("key")
            guard let stroke = SimulatorKeys.usage(named: key) else { throw Failure("Diffs doesn't know the key \(key).") }
            let modifiers = call.strings("modifiers").compactMap(SimulatorKeys.modifierUsage)
            await SimulatorKeys.press(stroke.usage, modifiers: modifiers + (stroke.shift ? [SimulatorKeys.shift] : []), on: session.input)
        case "button":
            let name = try call.required("button")
            if let android = session.android, name == "back" || name == "recents" {
                android.navigate(name == "back" ? .back : .recents)
                await android.flush()
                break
            }
            if session.android != nil, name == "siri" { throw Failure("Siri is only available on Apple simulators.") }
            guard let button = SimulatorInput.Button.named[name] else {
                throw Failure("button is one of \(SimulatorInput.Button.named.keys.sorted().joined(separator: ", ")).")
            }
            session.input.press(button, hold: name == "siri" ? 0.4 : 0.1)
            await session.input.flush()
        case "rotate":
            session.rotate(clockwise: call.string("direction") != "left")
            await session.input.flush()
            if let problem = session.android?.problem { throw Failure(problem) }
        case "open_url":
            do { try await session.open(url: try call.required("url")) } catch let failure as Failure { throw failure } catch {
                throw Failure("The simulator couldn't open it: \(error.localizedDescription)")
            }
        case "launch":
            do { try await session.launch(bundleID: try call.required("bundle_id")) } catch let failure as Failure {
                throw failure
            } catch {
                throw Failure("It didn't launch: \(error.localizedDescription)")
            }
        default:
            throw Failure("action is one of \(Self.actions.joined(separator: ", ")).")
        }
        return nil
    }

    /// The snapshot outline and the screenshot, as asked.
    private func reply(for session: SimulatorSession, outline: Bool, screenshot: Bool) async throws -> Reply {
        var text = ""
        if outline {
            do { text = try await session.outline() } catch {
                guard screenshot, session.android != nil else { throw Failure("Couldn't read the screen: \(error.localizedDescription)") }
                session.lastOutline = nil
                text = error.localizedDescription
            }
        }
        var png: Data?
        if screenshot {
            let data = try await session.screenshot(points: true)
            let file = try save(data)
            png = data
            text += (text.isEmpty ? "" : "\n\n") + "Screenshot saved to \(file.path(percentEncoded: false))"
        }
        return Reply(text: text, png: png)
    }

    private func record(_ call: ToolCall) async throws -> String {
        let caller = try call.requiredCaller()
        let recording = simulators.recordingSession(by: caller)
        guard try call.required("action") == "start" else {
            guard let recording else {
                throw Failure("You aren't recording. One that stopped by itself left its movie at the path start gave.")
            }
            guard let movie = await recording.stopRecording() else { throw Failure("The movie couldn't be written.") }
            return await AgentRecordings.summary(of: movie)
        }
        if let recording { throw Failure("You're already recording \(recording.device.name); stop that first.") }
        let session = try await bootedSession(call)
        do {
            let movie = try session.startRecording(for: caller)
            return "Recording \(session.device.name) to \(movie.path(percentEncoded: false)). Stop it with action stop."
        } catch {
            throw Failure("Couldn't record: \(error.localizedDescription)")
        }
    }

    private func close(_ call: ToolCall) async throws -> String {
        let caller = try call.requiredCaller()
        let session: SimulatorSession
        if let named = call.string("udid") {
            let id = await resolve(named)
            guard let found = simulators.session(udid: id) else { throw Failure("Unknown simulator. Use simulator_list.") }
            session = found
        } else if let current = simulators.session(for: caller) {
            session = current
        } else { return "Your chat shows no simulator." }
        if call.bool("shutdown") == true { try simulators.noteAgentUse(of: session.udid, by: caller) }
        simulators.close(session.udid, in: caller)
        if call.bool("shutdown") == true {
            try await session.shutDown()
            return "\(session.device.name) is out of your chat and shut down."
        }
        return "\(session.device.name) is out of your chat and still running."
    }

    // MARK: - Helpers

    /// Preserve case in AVD names. Accept a running emulator's ADB serial too.
    private func resolve(_ id: String) async -> String {
        if let uuid = UUID(uuidString: id) { return uuid.uuidString }
        await simulators.refreshDevices()
        return simulators.devices.first { $0.connection?.serial == id }?.udid ?? id
    }

    /// The booted simulator the call names, or else the one its chat shows.
    private func bootedSession(_ call: ToolCall) async throws -> SimulatorSession {
        let session: SimulatorSession
        if let named = call.string("udid") {
            let udid = await resolve(named)
            guard let found = simulators.session(udid: udid) else { throw Failure("No simulator has UDID \(udid); simulator_list lists them.") }
            if let caller = call.caller { try simulators.noteAgentUse(of: udid, by: caller) }
            if found.lastAgentUse == .distantPast { found.appleInput?.prepare() }
            found.lastAgentUse = .now
            session = found
        } else {
            let caller = try call.requiredCaller()
            guard let found = simulators.session(for: caller) else {
                throw Failure("Your chat shows no simulator; open one with simulator_open.")
            }
            try simulators.noteAgentUse(of: found.udid, by: caller)
            session = found
        }
        guard session.isBooted else { throw Failure("\(session.device.name) is shut down; boot it with simulator_open.") }
        if let android = session.android {
            session.screen.watch()
            _ = try await android.ready()
            if let caller = call.caller { try simulators.noteAgentUse(of: session.udid, by: caller) }
        }
        return session
    }

    private func save(_ png: Data) throws -> URL {
        let file = try AgentRecordings.temporaryFile(in: "Diffs Simulator Screenshots", extension: "png")
        try png.write(to: file)
        return file
    }
}

private extension ToolServer.ToolCall {
    /// The chat a local agent calls from.
    func requiredCaller() throws -> String {
        guard let caller else { throw ToolServer.Failure("Diffs couldn't tell which of its chats this call comes from.") }
        return caller
    }
}
