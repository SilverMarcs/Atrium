import AVKit

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// One playback and the host loader that must live as long as its item.
@MainActor
final class MediaPlayer {
    let player: AVPlayer
    private let loader: HostMediaLoader?
    private let nearby: Bool

    init?(_ source: MediaSource, in media: ChatMedia?) {
        switch source {
        case .web(let url):
            loader = nil
            nearby = false
            player = AVPlayer(url: url)
        case .host(let path):
            guard let media else { return nil }
            let loader = HostMediaLoader(fileName: source.fileName) { offset, length in
                try await media.mediaRange(path: path, offset: offset, length: length)
            }
            self.loader = loader
            nearby = media.host.isLocal || media.host.route == .localNetwork
            player = AVPlayer(playerItem: AVPlayerItem(asset: loader.asset()))
        }
        #if os(iOS)
        // Play aloud even with the ringer off.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        Self.audioOwner = self
        #endif
    }

    func start() {
        #if os(iOS)
        guard Self.audioOwner === self else { return }
        #endif
        // Skip the bandwidth estimate for nearby hosts, keeping stall recovery enabled.
        if nearby { player.playImmediately(atRate: 1) }
        else { player.play() }
    }

    func stop() {
        player.pause()
        #if os(iOS)
        guard Self.audioOwner === self else { return }
        Self.audioOwner = nil
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        try? session.setCategory(.soloAmbient, mode: .default)
        #endif
    }

    #if os(macOS)
    static func play(_ source: MediaSource, from poster: NSView?, in media: ChatMedia?) {
        guard let poster, !poster.subviews.contains(where: { $0 is InlinePlayerView }),
              let playback = MediaPlayer(source, in: media) else { return }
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
        view.playback = playback
        view.player = playback.player
        poster.addSubview(view)
        playback.start()
    }

    private static let audioArtworkHeight: CGFloat = 200
    #else
    private static weak var audioOwner: MediaPlayer?

    static func play(_ source: MediaSource, from poster: UIView?, in media: ChatMedia?) {
        guard poster?.window != nil, let playback = MediaPlayer(source, in: media) else { return }
        let controller = PlayerController()
        controller.playback = playback
        controller.player = playback.player
        present(controller, from: poster) { playback.start() }
    }

    static func present(_ controller: UIViewController, from poster: UIView?,
                        options: UIViewController.Transition.ZoomOptions? = nil, completion: (() -> Void)? = nil) {
        guard var presenter = poster?.window?.rootViewController else { return }
        while let presented = presenter.presentedViewController { presenter = presented }
        controller.modalPresentationStyle = .fullScreen
        controller.preferredTransition = .zoom(options: options) { [weak poster] _ in poster }
        presenter.present(controller, animated: true, completion: completion)
    }

    /// Dictation can take the audio session before the dismissal animation ends.
    static func relinquishAudio() {
        audioOwner?.stop()
    }
    #endif
}

#if os(macOS)
/// A player over a poster, which stops once the reply showing it scrolls away.
private final class InlinePlayerView: AVPlayerView {
    var playback: MediaPlayer?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { playback?.stop() }
    }
}
#else
private final class PlayerController: AVPlayerViewController {
    var playback: MediaPlayer?

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed { playback?.stop() }
    }
}
#endif
