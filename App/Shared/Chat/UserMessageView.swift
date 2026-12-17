import SwiftUI

/// A prompt in the timeline: its images and its bubble. Only padding, desktop
/// copy, and how a just-sent bubble flies in differ by platform.
struct UserMessageView: View {
    let text: String
    /// Pending prompts have bytes. Confirmed prompts load visible thumbnails
    /// through the same media cache as the full-screen viewer.
    var images: [Data] = []
    var imageCount = 0
    var messageID: String?
    var isFromAgent = false
    #if os(macOS)
    /// The timeline row of a prompt sent from here, whose bubble can fly in.
    var flightRowID: String?
    #else
    /// Finds this bubble's flight, if it was just sent. A bubble that can't
    /// have one (nil) skips the effect and never observes flights.
    var sendFlight: ((PromptFlights) -> PromptFlight?)?
    #endif
    @Environment(\.chatMedia) private var media
    @State private var viewedImages: ViewedImages?
    /// Names a sending prompt's images for the viewer, which zooms out of their thumbnails.
    @State private var imagesID = UUID()
    @Namespace private var namespace

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            let originals = originalURLs
            let urls = originals ?? PromptImageLoan.urls(id: imagesID, count: images.count)
            if !urls.isEmpty {
                HStack {
                    ForEach(urls.indices, id: \.self) { index in
                        Button {
                            viewedImages = originals.map { ViewedImages(urls: $0, startIndex: index) }
                                ?? ViewedImages(prompt: images, id: imagesID, startIndex: index)
                        } label: {
                            if let messageID, let media, originals != nil {
                                TranscriptThumbnail(media: media, messageID: messageID, index: index)
                            } else {
                                PromptImageThumbnail(data: images[index])
                            }
                        }
                        .buttonStyle(.plain)
                        #if os(iOS)
                        .matchedTransitionSource(id: urls[index], in: namespace) {
                            $0.clipShape(.rect(cornerRadius: PromptImageThumbnail.cornerRadius))
                        }
                        #endif
                    }
                }
                .contextMenu { PromptContextMenu(text: text) }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            if !text.isEmpty {
                PromptBubble(text: text, isFromAgent: isFromAgent)
                // Menu sits on the bubble itself so iOS lifts just the bubble, not the full-width row.
                #if os(iOS)
                .contentShape(.contextMenuPreview, .rect(cornerRadius: 20))
                #endif
                .contextMenu { PromptContextMenu(text: text) }
                #if os(macOS)
                .modifier(PromptFlightTarget(rowID: flightRowID))
                #else
                .modifier(PromptFlightTarget(flight: sendFlight))
                #endif
                .frame(maxWidth: .infinity, alignment: .trailing)
                #if os(macOS)
                .padding(.leading, 160)
                #else
                .padding(.leading, 60)
                #endif
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .textSelection(.enabled)
        .imageViewer($viewedImages, namespace: namespace)
    }

    /// The images as the host has them, for a prompt in its task's transcript.
    private var originalURLs: [URL]? {
        guard imageCount > 0, let messageID, let media else { return nil }
        let urls = (0..<imageCount).compactMap { media.url(of: .prompt(messageID: messageID, index: $0)) }
        return urls.count == imageCount ? urls : nil
    }
}

private struct TranscriptThumbnail: View {
    let media: ChatMedia
    let messageID: String
    let index: Int
    @State private var data: Data?
    @State private var failed = false

    var body: some View {
        Group {
            if let data { PromptImageThumbnail(data: data) }
            else if failed { Image(systemName: "photo.badge.exclamationmark").frame(width: 96, height: 96) }
            else { ProgressView().frame(width: 96, height: 96) }
        }
        .task(id: media.url(of: .prompt(messageID: messageID, index: index))) {
            let thumbnail = await media.host.promptImage(taskID: media.taskID, messageID: messageID, index: index, maxPixelSize: 256)
            guard !Task.isCancelled else { return }
            data = thumbnail
            failed = thumbnail == nil
        }
    }
}

private struct PromptContextMenu: View {
    let text: String

    var body: some View {
        if !text.isEmpty {
            Button("Copy", systemImage: "doc.on.doc") { Pasteboard.copy(text) }
        }
    }
}
