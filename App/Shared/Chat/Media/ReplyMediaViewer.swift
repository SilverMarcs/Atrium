import AVKit
import SwiftMediaViewer
import SwiftUI

/// A reply with video uses AVKit alongside the same zoomable photos as the image viewer.
struct ReplyMediaViewer: View {
    let gallery: ReplyGallery
    let media: ChatMedia?
    @Environment(\.dismiss) private var dismiss
    @State private var index: Int

    init(gallery: ReplyGallery, media: ChatMedia?) {
        self.gallery = gallery
        self.media = media
        _index = State(initialValue: gallery.startIndex)
    }

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(gallery.pages.indices, id: \.self) { position in
                    page(at: position)
                        .containerRelativeFrame([.horizontal, .vertical])
                        .clipped()
                        .id(position)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        // Set the offset before the scroll view starts reporting visible pages.
        .defaultScrollAnchor(UnitPoint(x: CGFloat(gallery.startIndex) / CGFloat(max(1, gallery.pages.count - 1)), y: 0.5),
                             for: .initialOffset)
        .scrollPosition(id: Binding(get: { index }, set: { if let next = $0 { index = next } }), anchor: .center)
        .scrollIndicators(.hidden)
        .scrollEdgeEffectHidden()
        .background(.black)
        .accessibilityAction(.escape) { dismiss() }
        #if os(macOS)
        .presentationSizing(.page)
        .focusable()
        .focusEffectDisabled()
        .onExitCommand { dismiss() }
        .onMoveCommand { direction in
            switch direction {
            case .left where index > 0: index -= 1
            case .right where index < gallery.pages.count - 1: index += 1
            default: break
            }
        }
        #else
        // In landscape, inset pages leave room for a neighboring page beside the current one.
        .ignoresSafeArea(.container)
        .overlay(alignment: .topTrailing) {
            Button("Close", systemImage: "xmark") { dismiss() }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.large)
                .padding()
        }
        #endif
    }

    @ViewBuilder
    private func page(at position: Int) -> some View {
        let page = gallery.pages[position]
        if page.source.playback == .video {
            if index == position {
                ReplyVideoPage(source: page.source, media: media)
            } else {
                placeholder(page).scaledToFit()
            }
        } else {
            CachedAsyncImage(url: page.url, targetSize: 4096) { placeholder(page) }
                .scaledToFit()
                .zoomable()
        }
    }

    @ViewBuilder
    private func placeholder(_ page: ReplyGallery.Page) -> some View {
        if let preview = page.preview { preview.resizable() }
        else { ProgressView() }
    }
}

/// Only the selected page owns a player, even when the pager preloads its neighbors.
private struct ReplyVideoPage: View {
    let source: MediaSource
    let media: ChatMedia?
    @State private var playback: MediaPlayer?

    var body: some View {
        VideoPlayer(player: playback?.player)
            .onAppear {
                playback = MediaPlayer(source, in: media)
                playback?.start()
            }
            .onDisappear {
                playback?.stop()
                playback = nil
            }
    }
}
