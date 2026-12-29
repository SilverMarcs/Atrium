import CoreGraphics
import Foundation

extension AndroidEmulator {
    /// UI Automator reports physical display pixels, including after rotation.
    /// The encoder can downsize the video, so map each axis independently.
    func snapshot(deadline: Date = .distantFuture) async throws -> SimulatorAccessibility.Snapshot {
        let connection = try await ready()
        // A transition can leave UI Automator without an active root. Retry
        // the read once, never the action that brought us here.
        for attempt in 0...1 {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(200)) }
            guard Date() < deadline else { break }
            let timeout = min(12, max(0.1, deadline.timeIntervalSinceNow))
            let output = try await connection.run(["exec-out", "uiautomator", "dump", "/dev/tty"], timeout: .seconds(timeout))
            guard device == connection else { throw SimulatorError("The emulator disconnected.") }
            if let start = output.range(of: "<hierarchy"), let end = output.range(of: "</hierarchy>"),
               start.lowerBound < end.upperBound {
                return try Self.parse(String(output[start.lowerBound..<end.upperBound]), size: pointSize, display: displaySize)
            }
        }
        throw SimulatorError("Android couldn't read this screen. Try simulator_snapshot with screenshot enabled.")
    }

    nonisolated static func parse(_ xml: String, size: CGSize, display: CGSize) throws -> SimulatorAccessibility.Snapshot {
        let document = try XMLDocument(xmlString: xml, options: .nodeLoadExternalEntitiesNever)
        let bounds = CGRect(origin: .zero, size: size)
        let width = (size.width > size.height) == (display.width > display.height) ? display.width : display.height
        let height = width == display.width ? display.height : display.width
        let sx = size.width / width, sy = size.height / height
        var app: String?
        var elements: [SimulatorAccessibility.Element] = []
        for case let node as XMLElement in try document.nodes(forXPath: "//node") {
            func attr(_ key: String) -> String? {
                guard let value = node.attribute(forName: key)?.stringValue, !value.isEmpty else { return nil }
                return value
            }
            if app == nil { app = attr("package") }
            guard let raw = attr("bounds") else { continue }
            let coords = raw.split(whereSeparator: { "[],".contains($0) }).compactMap { Double($0) }
            // Android clips scrolled children to their parent. Completely hidden
            // nodes can have inverted bounds, which CGRect would standardize
            // into a tappable rectangle on top of the neighboring view.
            guard coords.count == 4, coords[2] > coords[0], coords[3] > coords[1] else { continue }
            let frame = CGRect(x: coords[0] * sx, y: coords[1] * sy,
                               width: (coords[2] - coords[0]) * sx, height: (coords[3] - coords[1]) * sy).intersection(bounds)
            guard !frame.isEmpty else { continue }
            let name = attr("class")?.split(separator: ".").last.map(String.init) ?? ""
            let role: String
            switch name {
            case "EditText": role = "TextField"
            case "SeekBar": role = "Slider"
            case "CheckBox", "RadioButton", "Switch": role = name
            case "Button", "ImageButton": role = "Button"
            default:
                if attr("clickable") == "true" { role = "Button" }
                else if attr("scrollable") == "true" { role = "ScrollArea" }
                else { role = "StaticText" }
            }
            let text = attr("password") == "true" ? nil : attr("text")
            var label = attr("content-desc") ?? text
            let identifier = attr("resource-id")
            // List rows often put the click on the container and the title
            // on a child. A recycled row can have the same ID and bounds.
            if role == "Button", label == nil {
                let title = "(.//node[not(@password='true') and string-length(@text)>0]/@text)[1]"
                label = try node.nodes(forXPath: title).first?.stringValue
                if label == nil, identifier == nil { continue }
            }
            if label == nil, role == "StaticText", identifier == nil || name.hasSuffix("Layout") || name == "ViewGroup" { continue }
            let value = attr("checkable") == "true" ? attr("checked") : text
            elements.append(.init(role: role, label: label, value: value, identifier: identifier,
                                  isEnabled: attr("enabled") != "false", frame: frame))
            if elements.count == 400 { break }
        }
        return .init(app: app, bounds: bounds, elements: elements)
    }
}

extension SimulatorAccessibility.Snapshot {
    func validateAndroidTarget(_ element: SimulatorAccessibility.Element, ref: String, app expectedApp: String?) throws {
        guard app == expectedApp, elements.contains(where: {
            $0.identifier == element.identifier && $0.role == element.role && $0.label == element.label
                && $0.frame.contains(CGPoint(x: element.frame.midX, y: element.frame.midY))
        }) else { throw SimulatorError("\(ref) moved or is covered. Take a new simulator_snapshot.") }
    }
}
