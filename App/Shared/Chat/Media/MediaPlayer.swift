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
    static func play(_ source: MediaSource, from poster: NSView?, in media: ChatMedia?) async {
        guard let poster, !poster.subviews.contains(where: { $0 is InlinePlayerView }),
              let url = await source.playbackURL(in: media) else { return }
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
        view.player = AVPlayer(url: url)
        poster.addSubview(view)
        view.player?.play()
    }

    private static let audioArtworkHeight: CGFloat = 200
    #else
    static func play(_ source: MediaSource, from poster: UIView?, in media: ChatMedia?) async {
        guard let url = await source.playbackURL(in: media),
              var presenter = poster?.window?.rootViewController else { return }
        while let presented = presenter.presentedViewController { presenter = presented }
        // Plays aloud even with the ringer off, as something someone chose to play should.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        let controller = PlayerController()
        controller.player = AVPlayer(url: url)
        controller.preferredTransition = .zoom { [weak poster] _ in poster }
        presenter.present(controller, animated: true) {
            controller.player?.play()
        }
    }
    #endif

}

#if os(macOS)
/// A player over a poster, which stops once the reply showing it scrolls away.
private final class InlinePlayerView: AVPlayerView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { player?.pause() }
    }
}
#else
private final class PlayerController: AVPlayerViewController {
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard isBeingDismissed else { return }
        // Lets audio the player interrupted, such as music, carry on.
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
#endif
