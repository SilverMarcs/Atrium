import AVFoundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// What a reply shows for audio or video until it's tapped to play: a frame
/// of the video with a play button, or a card for audio, drawn as an image
/// so it lays out and opens like the reply's other images.
enum MediaPoster {
    /// The poster, or nil once the file is gone, which shows its caption as
    /// an image that couldn't load.
    @MainActor static func data(for source: MediaSource, in media: ChatMedia?, maxPixelSize: Int, displayScale: CGFloat) async -> Data? {
        switch source.playback {
        case .video:
            guard let frame = await frame(of: source, in: media, maxPixelSize: maxPixelSize) else { return nil }
            return withPlayButton(frame)
        case .audio:
            guard await isAvailable(source, in: media) else { return nil }
            return audioCard(named: source.fileName, scale: displayScale)
        case nil:
            return nil
        }
    }

    /// Reserve the same pixel bounds as the eventual image or poster.
    nonisolated static func size(for source: MediaSource, title: String?, sizes: [String: CGSize],
                                 maxPixelSize: Int, displayScale: CGFloat) -> CGSize? {
        if source.playback == .audio {
            let scale = max(displayScale, 1)
            return CGSize(width: audioCardSize.width * scale, height: audioCardSize.height * scale)
        }
        let size: CGSize?
        if let explicit = MediaPlayback.size(fromTitle: title) { size = explicit }
        else if case .host(let path) = source { size = sizes[path] }
        else { size = nil }
        guard let size, size.width > 0, size.height > 0 else { return nil }
        let scale = min(1, CGFloat(maxPixelSize) / max(size.width, size.height))
        return CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
    }

    private nonisolated static let audioCardSize = CGSize(width: 300, height: 68)

    /// The host draws a frame of its own files; a video on the web is read here.
    @concurrent private static func frame(of source: MediaSource, in media: ChatMedia?, maxPixelSize: Int) async -> CGImage? {
        switch source {
        case .host(let path):
            guard let data = await media?.image(atPath: path, maxPixelSize: maxPixelSize),
                  let image = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(image, 0, nil)
        case .web(let url):
            return await AVURLAsset(url: url).posterFrame(maxPixelSize: maxPixelSize)
        }
    }

    private nonisolated static func isAvailable(_ source: MediaSource, in media: ChatMedia?) async -> Bool {
        switch source {
        case .host(let path):
            guard let media else { return false }
            return (try? await media.mediaRange(path: path, offset: 0, length: 1)) != nil
        case .web:
            return true
        }
    }

    @MainActor private static func withPlayButton(_ frame: CGImage) -> Data? {
        let side = CGFloat(min(frame.width, frame.height))
        let button = min(max(side * 0.22, 56), 240)
        return render(scale: 1) {
            Image(decorative: frame, scale: 1)
                .overlay {
                    Circle()
                        .fill(.black.opacity(0.5))
                        .frame(width: button, height: button)
                        .overlay {
                            Image(systemName: "play.fill")
                                .font(.system(size: button * 0.4))
                                .foregroundStyle(.white)
                                .offset(x: button * 0.03)
                        }
                }
        }
    }

    /// Drawn at the screen's scale, so it shows at the same size in points everywhere.
    @MainActor private static func audioCard(named name: String, scale: CGFloat) -> Data? {
        render(scale: max(scale, 1)) {
            HStack(spacing: 12) {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 38))
                    .foregroundStyle(.white)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .font(.system(size: 15, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("Audio")
                        .font(.system(size: 13))
                        .opacity(0.6)
                }
                .foregroundStyle(.white)
                Spacer(minLength: 8)
                Image(systemName: "waveform")
                    .font(.system(size: 24))
                    .foregroundStyle(.white.opacity(0.5))
            }
            .padding(.horizontal, 16)
            .frame(width: audioCardSize.width, height: audioCardSize.height)
            .background(Color(white: 0.16))
        }
    }

    @MainActor private static func render(scale: CGFloat, @ViewBuilder _ content: () -> some View) -> Data? {
        let renderer = ImageRenderer(content: content().environment(\.colorScheme, .dark))
        renderer.scale = scale
        guard let image = renderer.cgImage else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}

extension MediaSource {
    /// The file's name, as a player or card titles it.
    nonisolated var fileName: String {
        switch self {
        case .web(let url): url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
        case .host(let path): URL(filePath: path).lastPathComponent
        }
    }
}
