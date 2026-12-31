import AVKit
import SwiftUI

/// Zooms playback and reply galleries out of the poster that was tapped, and
/// back into it on close. The chat owns presentation, so approval alerts can
/// wait until the viewer has closed.
@MainActor @Observable
final class MediaPresentation {
    private(set) var isPresented = false

    func play(_ source: MediaSource, from poster: UIView?, in media: ChatMedia?) {
        guard let presenter = presenter(for: poster), let poster,
              let playback = MediaPlayer(source, in: media) else { return }
        let controller = PlayerController()
        controller.player = playback.player
        controller.onDismiss = {
            playback.stop()
            self.isPresented = false
        }
        present(controller, from: poster, on: presenter) { playback.start() }
    }

    func show(_ gallery: ReplyGallery, from poster: UIView?, in media: ChatMedia?) {
        guard let presenter = presenter(for: poster), let poster else { return }
        let controller = GalleryController(rootView: ReplyMediaViewer(gallery: gallery, media: media))
        controller.overrideUserInterfaceStyle = .dark
        controller.onDismiss = { self.isPresented = false }
        let options = UIViewController.Transition.ZoomOptions()
        // A horizontal swipe pages the gallery; only a downward one closes it.
        options.interactiveDismissShouldBegin = {
            $0.willBegin && abs($0.velocity.dy) >= abs($0.velocity.dx)
        }
        present(controller, from: poster, on: presenter, options: options)
    }

    private func present(_ controller: UIViewController, from poster: UIView, on presenter: UIViewController,
                         options: UIViewController.Transition.ZoomOptions? = nil, completion: (() -> Void)? = nil) {
        controller.modalPresentationStyle = .fullScreen
        controller.preferredTransition = .zoom(options: options) { [weak poster] context in
            guard let poster else { return nil }
            return Self.standIn(for: poster, in: context)
        }
        isPresented = true
        presenter.present(controller, animated: true, completion: completion)
    }

    /// UIKit asserts if the view it zooms from leaves its superview while
    /// the transition starts, and a reply can drop or replace its poster at
    /// any layout: as it streams in, as the phone rotates, as the keyboard
    /// returns. Zoom from a copy that only this transition owns, over the
    /// poster, so the poster itself can come and go.
    private static func standIn(for poster: UIView, in context: UIViewController.Transition.ZoomSourceViewProviderContext) -> UIView? {
        guard let container = poster.superview, poster.window != nil, !poster.isHidden, !poster.bounds.isEmpty,
              poster.isDescendant(of: context.sourceViewController.view) else { return nil }
        let standIn = UIView(frame: poster.frame)
        standIn.isUserInteractionEnabled = false
        standIn.backgroundColor = poster.backgroundColor
        standIn.clipsToBounds = poster.clipsToBounds
        standIn.layer.contents = poster.layer.contents
        standIn.layer.contentsGravity = poster.layer.contentsGravity
        standIn.layer.contentsScale = poster.layer.contentsScale
        standIn.layer.cornerRadius = poster.layer.cornerRadius
        standIn.layer.cornerCurve = poster.layer.cornerCurve
        container.insertSubview(standIn, aboveSubview: poster)
        let remove = { standIn.removeFromSuperview() }
        if let coordinator = context.zoomedViewController.transitionCoordinator {
            coordinator.animate(alongsideTransition: nil) { _ in remove() }
        } else {
            // Keep it through the transition UIKit starts after this commit.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: remove)
        }
        return standIn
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

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed { onDismiss?() }
    }
}
