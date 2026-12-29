import AppKit

/// Reads the bezels Xcode installs in /Library/Developer/DeviceKit/Chrome.
///
/// Placement follows serve-sim's DeviceKit chrome reader
/// (https://github.com/EvanBacon/serve-sim, Apache-2.0).
extension SimulatorChrome {
    private static let chromeRoot = URL(filePath: "/Library/Developer/DeviceKit/Chrome")

    /// The simulator's own bezel, or nil when Xcode has none for it.
    static func read(for device: NSObject, screen screenSize: CGSize) -> SimulatorChrome? {
        guard let resources = resources(of: device),
              let profile = NSDictionary(contentsOf: resources.appending(path: "profile.plist")),
              let chromeID = profile["chromeIdentifier"] as? String else { return nil }
        return read(resources: resources, chromeID: chromeID, maskID: profile["framebufferMask"] as? String,
                    screen: screenSize, withButtons: true)
    }

    /// A foldable's bezel around its inner screen, which Xcode names for that
    /// screen alone. It has no side buttons: they're drawn for another phone,
    /// not where the foldable has them.
    static func readInner(for device: NSObject) -> SimulatorChrome? {
        guard let resources = resources(of: device),
              let capabilities = NSDictionary(contentsOf: resources.appending(path: "capabilities.plist"))?["capabilities"] as? [String: Any],
              let displays = capabilities["displays"] as? [[String: Any]],
              let inner = displays.first(where: { $0["deviceName"] as? String == SimulatorScreen.innerName }) else { return nil }
        let scale = max(number(inner["scale"]), 1)
        let screen = CGSize(width: number(inner["width"]) / scale, height: number(inner["height"]) / scale)
        guard screen.width > 0, screen.height > 0, let chromeID = inner["chromeIdentifier"] as? String else { return nil }
        return read(resources: resources, chromeID: chromeID, maskID: inner["framebufferMaskIdentifier"] as? String,
                    screen: screen, withButtons: false)
    }

    /// The device type's resources, where its profile and screen masks are.
    private static func resources(of device: NSObject) -> URL? {
        guard let type = device.value(forKey: "deviceType") as? NSObject,
              let typePath = type.value(forKey: "bundlePath") as? String else { return nil }
        return URL(filePath: typePath).appending(path: "Contents/Resources")
    }

    private static func read(resources: URL, chromeID: String, maskID: String?, screen screenSize: CGSize,
                             withButtons: Bool) -> SimulatorChrome? {
        let name = chromeID.replacingOccurrences(of: "com.apple.dt.devicekit.chrome.", with: "")
        guard name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return nil }
        let chromeResources = chromeRoot.appending(path: "\(name).devicechrome/Contents/Resources")
        guard let data = try? Data(contentsOf: chromeResources.appending(path: "chrome.json")),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let images = json["images"] as? [String: Any] else { return nil }
        func pdf(_ name: Any?) -> Drawing? {
            (name as? String).flatMap { Drawing(chromeResources.appending(path: "\($0).pdf")) }
        }

        let sizing = images["sizing"] as? [String: Any] ?? [:]
        let insets = NSEdgeInsets(top: number(sizing["topHeight"]), left: number(sizing["leftWidth"]),
                                  bottom: number(sizing["bottomHeight"]), right: number(sizing["rightWidth"]))
        let padding = images["devicePadding"] as? [String: Any] ?? [:]
        let pad = NSEdgeInsets(top: number(padding["top"]), left: number(padding["left"]),
                               bottom: number(padding["bottom"]), right: number(padding["right"]))
        let outerRadius = number(((json["paths"] as? [String: Any])?["simpleOutsideBorder"] as? [String: Any])?["cornerRadiusX"])

        // The case: one drawing, or nine pieces around the screen. A drawing
        // smaller than the screen, as a foldable's inner one's is, stretches
        // to the screen and the case's edges around it.
        let fittedSize = CGSize(width: screenSize.width + insets.left + insets.right,
                                height: screenSize.height + insets.top + insets.bottom)
        let bodyImage: Data
        let bodySize: CGSize
        if let composite = pdf(images["composite"]) {
            bodyImage = composite.data
            let size = composite.image.size
            let holdsScreen = size.width >= screenSize.width && size.height >= screenSize.height
            bodySize = holdsScreen ? size : fittedSize
        } else if let sliced = nineSlice(images: images, pdf: { pdf($0)?.image }, size: fittedSize) {
            bodyImage = sliced
            bodySize = fittedSize
        } else {
            return nil
        }
        let body = CGRect(origin: CGPoint(x: pad.left, y: pad.top), size: bodySize)
        let screen = CGRect(x: body.minX + (body.width - screenSize.width) / 2,
                            y: body.minY + (body.height - screenSize.height) / 2,
                            width: screenSize.width, height: screenSize.height)
        let mask = maskID.flatMap { Drawing(resources.appending(path: "\($0).pdf"))?.data }

        let inputs = withButtons ? json["inputs"] as? [[String: Any]] ?? [] : []
        let buttons = inputs.compactMap { input -> Button? in
            guard input["name"] is String, let image = pdf(input["image"]),
                  let page = input["usagePage"] as? Int, let usage = input["usage"] as? Int else { return nil }
            let offsets = input["offsets"] as? [String: Any] ?? [:]
            let normal = point(offsets["normal"]) ?? point(offsets["rollover"]) ?? .zero
            let rollover = point(offsets["rollover"]) ?? normal
            let origin = buttonOrigin(anchor: input["anchor"] as? String ?? "left", trailing: input["align"] as? String == "trailing",
                                      normal: normal, rollover: rollover, image: image.image.size, body: body)
            return Button(
                frame: CGRect(origin: origin, size: image.image.size), image: image.data, imageDown: pdf(input["imageDown"])?.data,
                press: .usage(page: UInt32(page), usage: UInt32(usage)),
                onTop: input["onTop"] as? Bool ?? false
            )
        }
        return SimulatorChrome(
            size: CGSize(width: body.maxX + pad.right, height: body.maxY + pad.bottom), body: body, screen: screen,
            bodyImage: bodyImage, screenMask: mask,
            screenCornerRadius: max(outerRadius - max(insets.left, insets.top), 0), buttons: buttons
        )
    }

    /// Where a side button sits: its rest place, mirrored from where it slides on hover.
    private static func buttonOrigin(anchor: String, trailing: Bool, normal: CGPoint, rollover: CGPoint,
                                     image: CGSize, body: CGRect) -> CGPoint {
        let rest = CGPoint(x: 2 * normal.x - rollover.x, y: 2 * normal.y - rollover.y)
        let alignedX = trailing ? body.maxX + rest.x - image.width : body.minX + rest.x
        switch anchor {
        case "right": return CGPoint(x: body.maxX + rest.x, y: body.minY + rest.y)
        case "top": return CGPoint(x: alignedX, y: body.minY + rest.y - image.height)
        case "bottom": return CGPoint(x: alignedX, y: body.maxY + rest.y)
        default: return CGPoint(x: body.minX + rollover.x - image.width / 2, y: body.minY + rollover.y)
        }
    }

    /// One of Xcode's PDFs.
    private struct Drawing {
        let data: Data
        let image: NSImage

        init?(_ file: URL) {
            guard let data = try? Data(contentsOf: file), let image = NSImage(data: data) else { return nil }
            (self.data, self.image) = (data, image)
        }
    }

    /// The case as a PDF, put together from its corners and edges.
    private static func nineSlice(images: [String: Any], pdf: (Any?) -> NSImage?, size: CGSize) -> Data? {
        guard let topLeft = pdf(images["topLeft"]), let top = pdf(images["top"]), let topRight = pdf(images["topRight"]),
              let right = pdf(images["right"]), let bottomRight = pdf(images["bottomRight"]), let bottom = pdf(images["bottom"]),
              let bottomLeft = pdf(images["bottomLeft"]), let left = pdf(images["left"]) else { return nil }
        let drawing = NSImage(size: size, flipped: true) { rect in
            let corner = topLeft.size
            let w = rect.width, h = rect.height
            topLeft.draw(in: CGRect(x: 0, y: 0, width: corner.width, height: corner.height))
            topRight.draw(in: CGRect(x: w - topRight.size.width, y: 0, width: topRight.size.width, height: topRight.size.height))
            bottomLeft.draw(in: CGRect(x: 0, y: h - bottomLeft.size.height, width: bottomLeft.size.width, height: bottomLeft.size.height))
            bottomRight.draw(in: CGRect(x: w - bottomRight.size.width, y: h - bottomRight.size.height,
                                        width: bottomRight.size.width, height: bottomRight.size.height))
            top.draw(in: CGRect(x: corner.width, y: 0, width: w - corner.width - topRight.size.width, height: top.size.height))
            bottom.draw(in: CGRect(x: bottomLeft.size.width, y: h - bottom.size.height,
                                   width: w - bottomLeft.size.width - bottomRight.size.width, height: bottom.size.height))
            left.draw(in: CGRect(x: 0, y: corner.height, width: left.size.width, height: h - corner.height - bottomLeft.size.height))
            right.draw(in: CGRect(x: w - right.size.width, y: topRight.size.height,
                                  width: right.size.width, height: h - topRight.size.height - bottomRight.size.height))
            // The middle, behind the screen.
            NSColor.black.setFill()
            CGRect(x: left.size.width, y: top.size.height, width: w - left.size.width - right.size.width,
                   height: h - top.size.height - bottom.size.height).fill()
            return true
        }
        let data = NSMutableData()
        var page = CGRect(origin: .zero, size: size)
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &page, nil) else { return nil }
        context.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        drawing.draw(in: page)
        NSGraphicsContext.restoreGraphicsState()
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    private static func number(_ value: Any?) -> CGFloat {
        (value as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0
    }

    private static func point(_ value: Any?) -> CGPoint? {
        guard let value = value as? [String: Any] else { return nil }
        return CGPoint(x: number(value["x"]), y: number(value["y"]))
    }
}
