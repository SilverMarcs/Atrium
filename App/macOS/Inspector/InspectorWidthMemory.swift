import AppKit
import SwiftUI

extension View {
    /// Sets the inspector column's widths and keeps it at the width last
    /// dragged for each chat on this Mac. A chat that was never resized
    /// opens at the last width set.
    func inspectorColumnWidth(min: CGFloat, ideal: CGFloat, max: CGFloat, rememberedFor chat: TaskRef?) -> some View {
        // SwiftUI opens the column at its ideal width, so it slides open
        // straight to the chat's width instead of being moved there after.
        inspectorColumnWidth(min: min, ideal: chat.flatMap(InspectorWidthMemory.savedWidth(for:)) ?? ideal, max: max)
            .background(InspectorWidthMemory(chat: chat))
    }
}

/// SwiftUI's inspector column has no width binding, so this finds the split
/// view item it sits in, saves the item's width after a drag and moves the
/// divider when the chat changes or anything but the user moves it.
struct InspectorWidthMemory: NSViewRepresentable {
    private static let widthsKey = "inspectorWidths"
    private static let lastWidthKey = "inspectorLastWidth"
    let chat: TaskRef?

    private static func key(for chat: TaskRef) -> String {
        "\(chat.hostID)/\(chat.taskID)"
    }

    /// The width a chat's inspector was last dragged to, else the last width set.
    static func savedWidth(for chat: TaskRef) -> CGFloat? {
        savedWidth(forKey: key(for: chat))
    }

    private static func savedWidth(forKey key: String) -> CGFloat? {
        let defaults = UserDefaults.standard
        let widths = defaults.dictionary(forKey: widthsKey) as? [String: Double] ?? [:]
        return (widths[key] ?? defaults.object(forKey: lastWidthKey) as? Double).map { CGFloat($0) }
    }

    static func transfer(from draft: TaskRef, to task: TaskRef) {
        let defaults = UserDefaults.standard
        var widths = defaults.dictionary(forKey: widthsKey) as? [String: Double] ?? [:]
        guard let width = widths.removeValue(forKey: key(for: draft)) else { return }
        let taskKey = key(for: task)
        widths[taskKey] = widths[taskKey] ?? width
        defaults.set(widths, forKey: widthsKey)
    }

    func makeNSView(context: Context) -> TrackerView { TrackerView() }

    func updateNSView(_ view: TrackerView, context: Context) {
        view.key = chat.map(Self.key(for:))
    }

    final class TrackerView: NSView {
        var key: String? {
            didSet {
                guard key != oldValue else { return }
                restore()
            }
        }
        private weak var splitView: NSSplitView?
        /// The split view's arranged subview holding the inspector.
        private weak var pane: NSView?
        private weak var item: NSSplitViewItem?
        private var resizeObserver: NSObjectProtocol?
        private var isRestoring = false
        private var settle: Task<Void, Never>?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detach()
            guard window != nil else { return }
            // The split view sets up its items after this view joins the window.
            DispatchQueue.main.async { [weak self] in
                guard let self, window != nil else { return }
                attach()
                restore()
            }
        }

        private func attach() {
            var view: NSView = self
            while let parent = view.superview {
                if let split = parent as? NSSplitView, split.isVertical,
                   let controller = split.delegate as? NSSplitViewController,
                   let item = controller.splitViewItems.first(where: { $0.viewController.view.isDescendant(of: view) }) {
                    splitView = split
                    pane = view
                    self.item = item
                    break
                }
                view = parent
            }
            guard let splitView, let item else { return }
            resizeObserver = NotificationCenter.default.addObserver(
                forName: NSSplitView.didResizeSubviewsNotification,
                object: splitView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.splitViewDidResize() }
            }
        }

        private func detach() {
            if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
            resizeObserver = nil
            settle?.cancel()
            splitView = nil
            pane = nil
            item = nil
        }

        /// A drag of the divider sets the chat's width; anything else that
        /// moves it is put back once it stops moving, so the column sliding
        /// open isn't pulled to its end on every frame. Resizing the window
        /// squeezes it freely.
        private func splitViewDidResize() {
            guard !isRestoring, let item, !item.isCollapsed,
                  let window, !window.inLiveResize else { return }
            settle?.cancel()
            if NSEvent.pressedMouseButtons & 1 != 0 {
                save()
            } else {
                settle = Task { [weak self] in
                    guard (try? await Task.sleep(for: .milliseconds(150))) != nil else { return }
                    self?.restore()
                }
            }
        }

        private func save() {
            guard let key, let pane, let item else { return }
            let width = Double(pane.frame.width)
            guard width >= item.minimumThickness else { return }
            let defaults = UserDefaults.standard
            var widths = defaults.dictionary(forKey: InspectorWidthMemory.widthsKey) as? [String: Double] ?? [:]
            guard widths[key] != width else { return }
            widths[key] = width
            defaults.set(widths, forKey: InspectorWidthMemory.widthsKey)
            defaults.set(width, forKey: InspectorWidthMemory.lastWidthKey)
        }

        private func restore() {
            guard let key, let splitView, let pane, let item, !item.isCollapsed,
                  let index = splitView.arrangedSubviews.firstIndex(of: pane), index > 0 else { return }
            guard let width = InspectorWidthMemory.savedWidth(forKey: key) else { return }
            guard abs(pane.frame.width - width) >= 1 else { return }
            isRestoring = true
            defer { isRestoring = false }
            // The divider sits before the pane, whose trailing edge stays put;
            // the split view clamps to the column's minimum and maximum. An
            // overlaid inspector doesn't leave room for the divider, so the
            // first move can land a point out.
            let position = pane.frame.maxX - width - splitView.dividerThickness
            splitView.setPosition(position, ofDividerAt: index - 1)
            let error = pane.frame.width - width
            if abs(error) >= 1 {
                splitView.setPosition(position + error, ofDividerAt: index - 1)
            }
        }
    }
}
