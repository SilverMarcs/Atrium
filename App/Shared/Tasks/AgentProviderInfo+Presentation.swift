import SwiftUI
#if os(macOS)
import AppKit
private typealias PlatformImage = NSImage
#else
import UIKit
private typealias PlatformImage = UIImage
#endif

extension AgentProviderInfo {
    /// Its icon, in the color of what it's drawn in: a symbol of this build's,
    /// or else the one its host sent. A host's has the size of a menu's
    /// symbols; `ProviderIcon` fits it to the text beside it.
    var image: Image {
        if let symbolName { return Image(symbolName) }
        if let hostImage { return hostImage }
        return Image(systemName: "sparkles")
    }

    private var symbolName: String? {
        switch id {
        case .codex: "openai.symbols"
        case .claude: "claude.symbols"
        case .antigravity: "antigravity.symbols"
        case .grok: "grok.symbols"
        default: nil
        }
    }

    /// The icon its host sent, when this build has no symbol for it.
    var hostImage: Image? {
        guard symbolName == nil, let icon, let image = Self.image(from: icon) else { return nil }
        #if os(macOS)
        return Image(nsImage: image).renderingMode(.template)
        #else
        return Image(uiImage: image).renderingMode(.template)
        #endif
    }

    var color: Color {
        tint.map { Color(red: $0.red, green: $0.green, blue: $0.blue) } ?? .primary
    }

    var iconColor: Color {
        // Keep a live icon without a color distinct from the secondary color of ended sessions.
        tint == nil ? color.opacity(0.8) : color
    }

    /// Lists draw the same few icons over and over.
    private static let images = NSCache<NSData, PlatformImage>()

    private static func image(from data: Data) -> PlatformImage? {
        if let image = images.object(forKey: data as NSData) { return image }
        #if os(macOS)
        guard let image = NSImage(data: data), image.size.height > 0 else { return nil }
        image.size = NSSize(width: 16 * image.size.width / image.size.height, height: 16)
        // Menus draw the image itself, without SwiftUI's rendering mode.
        image.isTemplate = true
        #else
        guard let source = UIImage(data: data)?.cgImage, source.height > 0 else { return nil }
        let image = UIImage(cgImage: source, scale: CGFloat(source.height) / 20, orientation: .up).withRenderingMode(.alwaysTemplate)
        #endif
        images.setObject(image, forKey: data as NSData)
        return image
    }
}
