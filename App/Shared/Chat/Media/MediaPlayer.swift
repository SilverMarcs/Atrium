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
        start(view.player, for: source, in: media)
    }

    private static let audioArtworkHeight: CGFloat = 200
    #else
    fileprivate static weak var audioOwner: PlayerController?

    static func play(_ source: MediaSource, from poster: UIView?, in media: ChatMedia?) {
        guard let (item, loader) = playerItem(for: source, in: media),
              var presenter = poster?.window?.rootViewController else { return }
        while let presented = presenter.presentedViewController { presenter = presented }
        // Plays aloud even with the ringer off, as something someone chose to play should.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        let controller = PlayerController()
        audioOwner = controller
        controller.loader = loader
        controller.player = AVPlayer(playerItem: item)
        controller.preferredTransition = .zoom { [weak poster] _ in poster }
        presenter.present(controller, animated: true) {
            guard audioOwner === controller else { return }
            start(controller.player, for: source, in: media)
        }
    }

    /// Dictation can take the audio session before the dismissal animation ends.
    /// Only the first of those two events should deactivate it.
    static func relinquishAudio() {
        guard let controller = audioOwner else { return }
        audioOwner = nil
        // Another window may still show the video. Leave it ready to resume.
        controller.player?.pause()
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        try? session.setCategory(.soloAmbient, mode: .default)
    }
    #endif

    /// Skip the initial bandwidth estimate for a nearby host. Leave automatic
    /// stall recovery enabled if the connection slows down during playback.
    private static func start(_ player: AVPlayer?, for source: MediaSource, in media: ChatMedia?) {
        if case .host = source, let host = media?.host, host.isLocal || host.route == .localNetwork {
            player?.playImmediately(atRate: 1)
        } else {
            player?.play()
        }
    }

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
        guard isBeingDismissed, MediaPlayer.audioOwner === self else { return }
        MediaPlayer.relinquishAudio()
    }
}
#endif
