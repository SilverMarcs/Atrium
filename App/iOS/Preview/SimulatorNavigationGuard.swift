import SwiftUI
import UIKit

/// The simulator owns horizontal drags, including drags from its screen edges.
/// Keep the navigation bar's Back button and restore normal navigation on exit.
struct SimulatorNavigationGuard: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) { controller.updateGestures() }
    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) { controller.restoreGestures() }

    final class Controller: UIViewController {
        private struct SavedGesture {
            weak var gesture: UIGestureRecognizer?
            let wasEnabled: Bool
        }
        private var saved: [SavedGesture] = []
        private var isVisible = false

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            isVisible = true
            updateGestures()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            updateGestures()
            transitionCoordinator?.animate(alongsideTransition: nil) { [weak self] _ in self?.updateGestures() }
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            updateGestures()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            isVisible = false
            restoreGestures()
        }

        func updateGestures() {
            guard isVisible, let navigationController else { return }
            for gesture in [navigationController.interactivePopGestureRecognizer,
                            navigationController.interactiveContentPopGestureRecognizer].compactMap({ $0 }) {
                if !saved.contains(where: { $0.gesture === gesture }) {
                    saved.append(SavedGesture(gesture: gesture, wasEnabled: gesture.isEnabled))
                }
                gesture.isEnabled = false
            }
        }

        func restoreGestures() {
            isVisible = false
            for state in saved { state.gesture?.isEnabled = state.wasEnabled }
            saved.removeAll()
        }
    }
}
