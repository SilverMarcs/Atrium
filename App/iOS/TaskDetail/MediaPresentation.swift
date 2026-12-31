import AVKit
import SwiftUI

/// The chat owns presentation, since a scrolling reply can replace its poster
/// while the viewer is open. Never ask UIKit to morph back into that view.
@MainActor @Observable
final class MediaPresentation {
    private(set) var isPresented = false

    func play(_ source: MediaSource, from poster: UIView?, in media: ChatMedia?) {
        guard let presenter = presenter(for: poster),
              let playback = MediaPlayer(source, in: media) else { return }
        let controller = PlayerController()
        controller.player = playback.player
        controller.onDismiss = {
            playback.stop()
            self.isPresented = false
        }
        controller.modalPresentationStyle = .fullScreen
        isPresented = true
        presenter.present(controller, animated: true) { playback.start() }
    }

    func show(_ gallery: ReplyGallery, from poster: UIView?, in media: ChatMedia?) {
        guard let presenter = presenter(for: poster) else { return }
        let controller = GalleryController(rootView: ReplyMediaViewer(gallery: gallery, media: media))
        controller.overrideUserInterfaceStyle = .dark
        controller.onDismiss = { self.isPresented = false }
        controller.modalPresentationStyle = .fullScreen
        isPresented = true
        presenter.present(controller, animated: true)
    }

    private func presenter(for poster: UIView?) -> UIViewController? {
        guard !isPresented, let poster, var presenter = poster.window?.rootViewController else { return nil }
        while let presented = presenter.presentedViewController { presenter = presented }
        guard !presenter.isBeingPresented, !presenter.isBeingDismissed,
              poster.isDescendant(of: presenter.view) else { return nil }
        return presenter
    }
}

private final class PlayerController: AVPlayerViewController {
    var onDismiss: (() -> Void)?

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed { onDismiss?() }
    }
}

private final class GalleryController: UIHostingController<ReplyMediaViewer> {
    var onDismiss: (() -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        let swipe = UISwipeGestureRecognizer(target: self, action: #selector(closeGallery))
        swipe.direction = .down
        view.addGestureRecognizer(swipe)
    }

    @objc private func closeGallery() {
        dismiss(animated: true)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed { onDismiss?() }
    }
}
