import SwiftUI
import SwiftMarkdownView

/// Renders an agent's Markdown natively with TextKit, the same way LynkChat
/// does: syntax-highlighted code blocks with copy buttons, tables, quotes,
/// lists, headings and images. Images load from the web, or from the task's
/// host for the paths an agent writes, and open in the image viewer when tapped.
/// Audio and video written the same way show a poster and play when tapped:
/// in place on Mac, full screen on iOS.
struct MarkdownText: View {
    /// Sharp at a reply's width on any screen.
    private static let imagePixelSize = 1600

    let text: String
    @Environment(\.chatMedia) private var media
    @Environment(\.displayScale) private var displayScale
    @State private var viewedImage: ViewedImages?
    @Namespace private var namespace

    // SwiftMarkdownView compares loaders by ID, including when an image's
    // dimensions first appear after a cached snapshot.
    private nonisolated struct LoaderID: Hashable, Sendable {
        let host: String?
        let task: String?
        let scale: CGFloat
        let sizes: [String: CGSize]
    }

    var body: some View {
        let mediaSizes = media?.sizes ?? [:]
        SwiftMarkdownView(text)
            .chatMarkdownStyle()
            // The same path means a different file in another chat or on another
            // host, and audio cards are drawn for the screen's scale.
            .markdownImageLoader(
                id: LoaderID(host: media?.host.id, task: media?.taskID, scale: displayScale, sizes: mediaSizes),
                placeholderSize: { [displayScale, mediaSizes] image in
                    MediaSource(image.source).flatMap {
                        MediaPoster.size(for: $0, title: image.title, sizes: mediaSizes,
                                         maxPixelSize: Self.imagePixelSize, displayScale: displayScale)
                    }
                }
            ) { [media, displayScale] source in
                guard let source = MediaSource(source) else { return nil }
                // Audio and video show as a poster, and play when tapped.
                if source.playback != nil {
                    return await MediaPoster.data(for: source, in: media, maxPixelSize: Self.imagePixelSize, displayScale: displayScale)
                }
                return await source.imageData(from: media, maxPixelSize: Self.imagePixelSize)
            }
            .onMarkdownImageTap { tap in
                if let source = MediaSource(tap.image.source), source.playback != nil {
                    MediaPlayer.play(source, from: tap.sourceView, in: media)
                } else {
                    viewedImage = ViewedImages(tap, in: media)
                }
            }
            .transaction { $0.animation = nil }
            .imageViewer($viewedImage, namespace: namespace)
    }
}

extension View {
    /// The font size and code theme chat Markdown shows in.
    func chatMarkdownStyle() -> some View {
        modifier(ChatMarkdownStyle())
    }
}

private struct ChatMarkdownStyle: ViewModifier {
    #if os(iOS)
    private let fontSize = ChatFontSize.iOS
    #else
    @AppStorage(ChatFontSize.key) private var fontSize = ChatFontSize.default
    #endif

    func body(content: Content) -> some View {
        content
            .markdownFontSize(fontSize)
            .markdownCodeTheme(light: "atom-one-light", dark: "atom-one-dark")
    }
}

extension ViewedImages {
    /// The tapped image and the rest of its gallery, to swipe between,
    /// leaving out any that can't load or that play. Nil if the tapped one can't.
    @MainActor init?(_ tap: MarkdownImageTap, in media: ChatMedia?) {
        let urls = tap.images.map { image in
            MediaSource(image.source).flatMap { $0.playback == nil ? $0.url(in: media) : nil }
        }
        guard urls[tap.index] != nil else { return nil }
        self.init(urls: urls.compactMap(\.self), startIndex: urls[..<tap.index].count { $0 != nil })
        // SwiftMarkdownView draws the uncropped image directly into the tapped layer.
        #if os(macOS)
        let contents = tap.sourceView?.layer?.contents
        #else
        let contents = tap.sourceView?.layer.contents
        #endif
        if let contents, CFGetTypeID(contents as CFTypeRef) == CGImage.typeID {
            previews[startIndex] = Image(decorative: contents as! CGImage, scale: 1)
        }
    }
}
