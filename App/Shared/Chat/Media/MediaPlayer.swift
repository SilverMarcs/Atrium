import AVKit

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Where each audio or video in a chat was left, kept in memory while the chat
/// is open, so it carries on from there when it plays again.
@MainActor
final class PlaybackPositions {
    private var times: [MediaSource: CMTime] = [:]

    func resume(_ source: MediaSource, in player: AVPlayer) {
        // Exact, as a screen recording can go many seconds between key frames.
        if let time = times[source] { player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) }
    }

    func save(_ source: MediaSource, from player: AVPlayer) {
        // Until it loads, a player doesn't know where it is.
        guard let item = player.currentItem, item.status == .readyToPlay else { return }
        let time = player.currentTime()
        // One that played to its end starts over.
        let isFinished = item.duration.isNumeric && (item.duration - time).seconds < 0.5
        times[source] = isFinished ? nil : time
    }
}

/// One playback and the host loader that must live as long as its item.
@MainActor
final class MediaPlayer {
    let player: AVPlayer
    private let loader: HostMediaLoader?
    private let nearby: Bool
    private let source: MediaSource
    private let positions: PlaybackPositions?

    init?(_ source: MediaSource, in media: ChatMedia?) {
        self.source = source
        positions = media?.positions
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
        positions?.resume(source, in: player)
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
        positions?.save(source, from: player)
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
#endif
