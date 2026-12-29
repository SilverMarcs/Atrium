import SwiftUI
import SwiftMarkdownView

/// Renders an agent's Markdown natively with TextKit, the same way LynkChat
/// does: syntax-highlighted code blocks with copy buttons, tables, quotes,
/// lists, headings and images. Images load from the web, or from the task's
/// host for the paths an agent writes, and open in the image viewer when tapped.
/// Pictures and videos page together within this reply.
struct MarkdownText: View {
    /// Sharp at a reply's width on any screen.
    private static let imagePixelSize = 1600

    let text: String
    var reply: ReplyGallery.Context?
    @Environment(\.chatMedia) private var media
    @Environment(\.displayScale) private var displayScale
    @State private var pendingTap: MarkdownImageTap?
    @State private var viewedImage: ViewedImages?
    #if os(macOS)
    @State private var gallery: ReplyGallery?
    #endif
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
            // The renderer can keep its original callback while later sections
            // stream in. Resolve the tap against the reply as it stands now.
            .onMarkdownImageTap { pendingTap = $0 }
            .task(id: pendingTap?.sourceView) {
                guard let tap = pendingTap else { return }
                await open(tap)
                if !Task.isCancelled { pendingTap = nil }
            }
            .transaction { $0.animation = nil }
            .imageViewer($viewedImage, namespace: namespace)
            #if os(macOS)
            .sheet(item: $gallery) { ReplyMediaViewer(gallery: $0, media: media) }
            #endif
    }

    private func open(_ tap: MarkdownImageTap) async {
        guard let source = MediaSource(tap.image.source) else { return }
        if source.playback == .audio {
            MediaPlayer.play(source, from: tap.sourceView, in: media)
            return
        }
        guard let selection = await ReplyGallery(tap, reply: reply, in: media),
              !Task.isCancelled, tap.sourceView?.window != nil else { return }
        if selection.pages.count == 1, source.playback == .video {
            MediaPlayer.play(source, from: tap.sourceView, in: media)
        } else if let images = selection.images {
            viewedImage = images
        } else {
            #if os(macOS)
            gallery = selection
            #else
            let viewer = ReplyMediaViewer(gallery: selection, media: media)
            let controller = UIHostingController(rootView: viewer)
            controller.overrideUserInterfaceStyle = .dark
            let options = UIViewController.Transition.ZoomOptions()
            // A horizontal swipe at the first page should stay in the viewer.
            options.interactiveDismissShouldBegin = {
                $0.willBegin && abs($0.velocity.dy) >= abs($0.velocity.dx)
            }
            MediaPlayer.present(controller, from: tap.sourceView, options: options)
            #endif
        }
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
