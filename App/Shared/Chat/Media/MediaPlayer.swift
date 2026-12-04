import AVKit

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Plays audio or video a reply shows, from the poster that was tapped: in
/// its place on Mac, and full screen on iPhone and iPad, zooming from it.
@MainActor
enum MediaPlayer {
    #if os(macOS)
    static func play(_ source: MediaSource, from poster: NSView?, in media: ChatMedia?) {
        guard let poster, !poster.subviews.contains(where: { $0 is InlinePlayerView }),
              let (item, loader) = playerItem(for: source, in: media) else { return }
        var frame = poster.bounds
        if source.playback == .audio {
            // Only the controls bar, at the card's bottom: the artwork AVKit
            // draws above it for audio lies outside the card, which clips it.
            frame.origin.y -= Self.audioArtworkHeight
            frame.size.height += Self.audioArtworkHeight
        }
        let view = InlinePlayerView(frame: frame)
        view.autoresizingMask = [.width, .height]
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = source.playback == .video
        view.loader = loader
        view.player = AVPlayer(playerItem: item)
        poster.addSubview(view)
        view.player?.play()
    }

    private static let audioArtworkHeight: CGFloat = 200
    #else
    static func play(_ source: MediaSource, from poster: UIView?, in media: ChatMedia?) {
        guard let (item, loader) = playerItem(for: source, in: media),
              var presenter = poster?.window?.rootViewController else { return }
        while let presented = presenter.presentedViewController { presenter = presented }
        // Plays aloud even with the ringer off, as something someone chose to play should.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        let controller = PlayerController()
        controller.loader = loader
        controller.player = AVPlayer(playerItem: item)
        controller.preferredTransition = .zoom { [weak poster] _ in poster }
        presenter.present(controller, animated: true) {
            controller.player?.play()
        }
    }
    #endif

    /// The file to play: from the web as it is, or streamed from the task's
    /// host through a loader, which must live as long as the item.
    private static func playerItem(for source: MediaSource, in media: ChatMedia?) -> (AVPlayerItem, HostMediaLoader?)? {
        switch source {
        case .web(let url):
            return (AVPlayerItem(url: url), nil)
        case .host(let path):
            guard let media else { return nil }
            let loader = HostMediaLoader(fileName: source.fileName) { offset, length in
                try await media.mediaRange(path: path, offset: offset, length: length)
            }
            return (AVPlayerItem(asset: loader.asset()), loader)
        }
    }
}

#if os(macOS)
/// A player over a poster, which stops once the reply showing it scrolls away.
private final class InlinePlayerView: AVPlayerView {
    var loader: HostMediaLoader?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { player?.pause() }
    }
}
#else
private final class PlayerController: AVPlayerViewController {
    var loader: HostMediaLoader?

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard isBeingDismissed else { return }
        // Lets audio the player interrupted, such as music, carry on.
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
#endif
