import SwiftMarkdownView
import SwiftUI

/// An ordered snapshot of the pictures and videos shown in one reply.
struct ReplyGallery: Identifiable {
    struct Context {
        let sections: [AssistantReply.Section]
        let blockID: String
    }

    struct Page {
        let source: MediaSource
        let url: URL
        var preview: Image?

        init?(_ image: MarkdownImage, in media: ChatMedia?, preview: Image? = nil) {
            guard let source = MediaSource(image.source), source.playback != .audio,
                  let url = source.url(in: media) else { return nil }
            self.source = source
            self.url = url
            self.preview = preview
        }
    }

    let id = UUID()
    let pages: [Page]
    let startIndex: Int

    init?(_ tap: MarkdownImageTap, reply: Context?, in media: ChatMedia?) async {
        let document = tap.documentImages
        var pages: [Page] = []
        var selected: Int?
        func appendTappedDocument() {
            for (index, item) in document.items.enumerated() {
                guard let page = Page(item.image, in: media, preview: item.preview) else { continue }
                if index == document.index { selected = pages.count }
                pages.append(page)
            }
        }

        // A page or divider can split one reply into multiple Markdown documents.
        // Only render other documents that might contain media, and only on tap.
        if let reply {
            for block in reply.sections.lazy.flatMap(\.content) {
                if block.id == reply.blockID {
                    appendTappedDocument()
                } else if let text = block.text, text.contains("![") {
                    let renderer = MarkdownRenderer(fontSize: ChatFontSize.default, themeName: "atom-one-light")
                    let other = await renderer.render(text)
                    pages += other.imageBlocks.compactMap { Page($0.image, in: media) }
                }
            }
        } else {
            appendTappedDocument()
        }
        guard let selected else { return nil }
        self.pages = pages
        startIndex = selected
    }

    /// Keep the existing image viewer wherever it supports paging.
    var images: ViewedImages? {
        #if os(macOS)
        // The package's Mac photo viewer pages only with buttons and keys.
        guard pages.count == 1 else { return nil }
        #endif
        guard pages.allSatisfy({ $0.source.playback == nil }) else { return nil }
        var images = ViewedImages(urls: pages.map(\.url), startIndex: startIndex)
        images.showsPageIndicator = false
        for (index, page) in pages.enumerated() { images.previews[index] = page.preview }
        return images
    }
}

private extension MarkdownImageTap {
    typealias Item = (image: MarkdownImage, preview: Image?)

    /// The tap only names adjacent thumbnails. Use the rendered TextKit blocks
    /// so captions don't split the viewer, code samples stay out, and repeated
    /// URLs keep their own positions. Fall back to the tapped grid without layout.
    @MainActor var documentImages: (items: [Item], index: Int) {
        #if os(macOS)
        typealias TextView = NSTextView
        #else
        typealias TextView = UITextView
        #endif
        if let sourceView, let container = sourceView.superview,
           let text = container.subviews.compactMap({ $0 as? TextView }).first,
           let layout = text.layoutManager as? MarkdownLayoutManager,
           let textContainer = layout.textContainers.first {
            let frames = layout.imageBlockFrames(in: textContainer)
            let point = text.convert(CGPoint(x: sourceView.bounds.midX, y: sourceView.bounds.midY), from: sourceView)
            if let selected = frames.firstIndex(where: { $0.frame.contains(point) && $0.imageBlock.image == image }) {
                // SwiftMarkdownView draws each uncropped photo or poster in its layer.
                var previews: [CGRect: Image] = [:]
                for view in container.subviews where !view.isHidden {
                    previews[view.frame] = Self.preview(of: view)
                }
                let items = frames.map { ($0.imageBlock.image, previews[text.convert($0.frame, to: container)]) }
                return (items, selected)
            }
        }
        var items: [Item] = images.map { ($0, nil) }
        if let sourceView { items[index].preview = Self.preview(of: sourceView) }
        return (items, index)
    }

    @MainActor static func preview(of view: PlatformView) -> Image? {
        #if os(macOS)
        let contents = view.layer?.contents
        #else
        let contents = view.layer.contents
        #endif
        guard let contents, CFGetTypeID(contents as CFTypeRef) == CGImage.typeID else { return nil }
        return Image(decorative: contents as! CGImage, scale: 1)
    }
}
