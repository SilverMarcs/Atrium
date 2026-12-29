import SwiftUI
import SwiftMediaViewer

/// A gallery starting at the image tapped in chat.
struct ViewedImages: Identifiable {
    let urls: [URL]
    let startIndex: Int
    var showsPageIndicator = true
    /// Images already visible in chat, available while the originals load.
    var previews: [Int: Image] = [:]
    /// Keeps a sending prompt's images loadable while they're open.
    var loan: PromptImageLoan?
    let id = UUID()

    init(urls: [URL], startIndex: Int, previews: [Data] = []) {
        self.urls = urls
        self.startIndex = startIndex
        for (index, data) in previews.enumerated() {
            self.previews[index] = Image(data: data)
        }
    }

    /// The images a prompt on its way sends, which live only in memory, lent under `id`.
    init(prompt images: [Data], id: UUID, startIndex: Int) {
        let loan = PromptImageLoan(images, id: id)
        self.init(urls: loan.urls, startIndex: startIndex)
        self.loan = loan
    }

    /// The images attached to a draft, which live only in memory, each lent under its own id.
    init(draft images: [ComposerImage], startIndex: Int) {
        let loan = PromptImageLoan(draft: images)
        self.init(urls: loan.urls, startIndex: startIndex)
        self.loan = loan
    }
}

extension View {
    /// Shows `images` full screen, or in a large sheet on Mac. On iOS it zooms
    /// from the view marked as each image's `matchedTransitionSource` in `namespace`.
    func imageViewer(_ images: Binding<ViewedImages?>, namespace: Namespace.ID) -> some View {
        modifier(ImageViewer(images: images, namespace: namespace))
    }
}

private struct ImageViewer: ViewModifier {
    @Binding var images: ViewedImages?
    let namespace: Namespace.ID

    private func modal(for images: ViewedImages) -> some View {
        SMVImageModal(urls: images.urls, startIndex: images.startIndex, targetSize: 4096,
                      namespace: namespace, showsPageIndicator: images.showsPageIndicator, previews: images.previews)
    }

    func body(content: Content) -> some View {
        #if os(macOS)
        content.sheet(item: $images) { images in
            NavigationStack {
                modal(for: images)
                    .toolbar {
                        ToolbarItem(placement: .close) {
                            Button(role: .close) { self.images = nil }
                        }
                    }
            }
            // As wide as a page, and as tall as the image is at that width.
            .presentationSizing(.page.fitted(horizontal: false, vertical: true))
        }
        #else
        content.fullScreenCover(item: $images) { images in
            modal(for: images)
        }
        #endif
    }
}
