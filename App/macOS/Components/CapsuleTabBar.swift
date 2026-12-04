import AppKit
import SwiftUI

/// One capsule of a `CapsuleTabBar`.
struct CapsuleTab<ID: Hashable>: Identifiable {
    enum Status {
        case none
        /// The chat's agent works in it: yellow sparkles.
        case agentUsing
        case loading
        /// A dot where its close button goes, until hovered.
        case unsaved
    }

    let id: ID
    var title: String
    var icon: Image?
    /// In italics, as a preview tab that the next thing opened takes over.
    var isItalic = false
    var help: String
    var status = Status.none
    /// Just its icon, at the start of the row, where it stays.
    var isPinned = false
}

/// Tabs as a row of capsules sharing its width, as the app's terminal tabs
/// once were, with a glass circle for a new tab after them: a button, or a
/// menu of kinds of tab. Hovering a tab shows its close button, and a middle
/// click closes it; dragging one sideways moves it.
struct CapsuleTabBar<ID: Hashable, NewTab: View>: View {
    let tabs: [CapsuleTab<ID>]
    let selected: ID?
    let select: (ID) -> Void
    let close: (ID) -> Void
    /// Moves a tab to another place in the row.
    let move: (ID, Int) -> Void
    /// A double click on a tab, such as to keep a preview.
    var openTab: ((ID) -> Void)?
    @ViewBuilder let newTab: NewTab
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered: ID?
    @State private var hoveredClose: ID?
    /// The tab being dragged, where it started and how far it has gone.
    @State private var drag: (id: ID, startX: CGFloat, translation: CGFloat)?

    private static var separatorWidth: CGFloat { 5 }
    private static var pinnedWidth: CGFloat { 36 }
    private static var space: String { "capsuleTabs" }
    /// Each tab's height, and the strip's within its inset.
    private static var tabHeight: CGFloat { 24 }
    /// Circular, as a continuous capsule's fill pokes out past its inset
    /// border at the ends.
    private static var shape: Capsule { Capsule(style: .circular) }

    var body: some View {
        HStack(spacing: 5) {
            strip
            newTab
                .labelStyle(.iconOnly)
                .menuStyle(.button)
                // As tall as the strip, as the terminal tabs' button was.
                .controlSize(.large)
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 3)
        .animation(.default, value: tabs.count)
    }

    private var strip: some View {
        GeometryReader { proxy in
            let widths = widths(in: proxy.size.width)
            let xs = positions(of: widths)
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(tabs.enumerated(), id: \.element.id) { index, tab in
                        if index > 0 { separator(before: index) }
                        item(tab, index: index, widths: widths, xs: xs)
                    }
                }
                .coordinateSpace(name: Self.space)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
        }
        .frame(height: Self.tabHeight)
        // The selected capsule inset alike on every side.
        .padding(2)
        .background(
            Self.shape
                .fill(colorScheme == .dark ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.fill.secondary))
                // A hairline edge in light mode, as TextEdit's tabs have.
                .strokeBorder(colorScheme == .light ? AnyShapeStyle(.fill.secondary) : AnyShapeStyle(.clear), lineWidth: 0.5)
        )
    }

    /// Each tab's width: a pinned tab's own, the rest sharing what's left.
    private func widths(in total: CGFloat) -> [CGFloat] {
        let pinned = tabs.count { $0.isPinned }
        let others = tabs.count - pinned
        let room = total - CGFloat(max(tabs.count - 1, 0)) * Self.separatorWidth - CGFloat(pinned) * Self.pinnedWidth
        let width = max(room / CGFloat(max(others, 1)), 90)
        return tabs.map { $0.isPinned ? Self.pinnedWidth : width }
    }

    /// Where each tab starts along the row.
    private func positions(of widths: [CGFloat]) -> [CGFloat] {
        var x: CGFloat = 0
        return widths.map { width in
            defer { x += width + Self.separatorWidth }
            return x
        }
    }

    @ViewBuilder
    private func item(_ tab: CapsuleTab<ID>, index: Int, widths: [CGFloat], xs: [CGFloat]) -> some View {
        capsule(tab, width: widths[index])
            .offset(x: drag.map { $0.id == tab.id ? $0.startX + $0.translation - xs[index] : 0 } ?? 0)
            .zIndex(drag?.id == tab.id ? 1 : 0)
            .simultaneousGesture(dragGesture(tab, index: index, widths: widths, xs: xs), isEnabled: !tab.isPinned)
            .overlay(alignment: .leading) {
                if !tab.isPinned {
                    leadingMark(tab)
                        .padding(.leading, 6)
                }
            }
            .background {
                if !tab.isPinned { MiddleClick { close(tab.id) } }
            }
            .onHover { hovered = $0 ? tab.id : (hovered == tab.id ? nil : hovered) }
    }

    /// The close button while hovered; else a dot for unsaved changes.
    @ViewBuilder
    private func leadingMark(_ tab: CapsuleTab<ID>) -> some View {
        if hovered == tab.id {
            Button("Close Tab", systemImage: "xmark") {
                hovered = nil
                hoveredClose = nil
                close(tab.id)
            }
            .labelStyle(.iconOnly)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .frame(width: 16, height: 16)
            .background(Circle().fill(hoveredClose == tab.id ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear)))
            .contentShape(.circle)
            .buttonStyle(.plain)
            .onHover { hoveredClose = $0 ? tab.id : (hoveredClose == tab.id ? nil : hoveredClose) }
        } else if tab.status == .unsaved {
            Circle()
                .fill(.secondary)
                .frame(width: 6, height: 6)
                .frame(width: 16, height: 16)
                .help("Unsaved changes")
        }
    }

    private func capsule(_ tab: CapsuleTab<ID>, width: CGFloat) -> some View {
        let isSelected = selected == tab.id
        return Button {
            select(tab.id)
        } label: {
            Group {
                if tab.isPinned {
                    icon(of: tab, isSelected: isSelected)
                        .frame(height: 16)
                        .accessibilityLabel(tab.title)
                } else {
                    HStack(spacing: 0) {
                        Color.clear.frame(width: 10, height: 10)
                        HStack(spacing: 4) {
                            icon(of: tab, isSelected: false)
                            Text(tab.title)
                                .font(.subheadline)
                                .fontWeight(.medium)
                                .italic(tab.isItalic)
                                .foregroundStyle(isSelected ? .primary : .secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .frame(maxWidth: .infinity)
                        indicator(for: tab)
                    }
                    .padding(.horizontal, 10)
                }
            }
            .frame(width: width, height: Self.tabHeight)
            .background(
                Self.shape
                    .fill(background(isSelected: isSelected, isHovered: hovered == tab.id))
                    // A lit edge in dark mode, as TextEdit's tabs have; in
                    // light mode, plain white on the gray strip.
                    .strokeBorder(isSelected && colorScheme == .dark ? AnyShapeStyle(.separator) : AnyShapeStyle(.clear), lineWidth: 1)
            )
            .contentShape(Self.shape)
        }
        .buttonStyle(.plain)
        .simultaneousGesture(TapGesture(count: 2).onEnded { openTab?(tab.id) }, isEnabled: openTab != nil)
        .help(tab.help)
    }

    @ViewBuilder
    private func icon(of tab: CapsuleTab<ID>, isSelected: Bool) -> some View {
        if let icon = tab.icon {
            icon
                .resizable()
                .scaledToFit()
                .frame(width: 13, height: 13)
                .foregroundStyle(isSelected ? .primary : .secondary)
        }
    }

    /// Moves the tab as it's dragged past the middle of another.
    private func dragGesture(_ tab: CapsuleTab<ID>, index: Int, widths: [CGFloat], xs: [CGFloat]) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.space))
            .onChanged { value in
                let startX = drag.flatMap { $0.id == tab.id ? $0.startX : nil } ?? xs[index]
                drag = (tab.id, startX, value.translation.width)
                let middle = startX + value.translation.width + widths[index] / 2
                let target = tabs.indices.filter { $0 != index && xs[$0] + widths[$0] / 2 < middle }.count
                if target != index {
                    withAnimation(.snappy(duration: 0.18)) { move(tab.id, target) }
                }
            }
            .onEnded { _ in
                withAnimation(.snappy(duration: 0.18)) { drag = nil }
            }
    }

    /// The agent's sparkles while it uses the tab, else a spinner while the page loads.
    private func indicator(for tab: CapsuleTab<ID>) -> some View {
        Group {
            switch tab.status {
            case .agentUsing:
                Image(systemName: "sparkles")
                    .font(.caption2)
                    .foregroundStyle(.yellow)
                    .help("The agent is using this tab")
            case .loading:
                ProgressView()
                    .controlSize(.mini)
            case .none, .unsaved:
                Color.clear
            }
        }
        .frame(width: 12, height: 12)
    }

    private func background(isSelected: Bool, isHovered: Bool) -> AnyShapeStyle {
        if isSelected {
            return colorScheme == .dark ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.background)
        }
        return isHovered ? AnyShapeStyle(.quinary) : AnyShapeStyle(.clear)
    }

    /// A line between two tabs, unless either is the selected one.
    private func separator(before index: Int) -> some View {
        let show = selected != tabs[index - 1].id && selected != tabs[index].id
        return Rectangle()
            .fill(.separator)
            .frame(width: 1, height: 16)
            .padding(.horizontal, 2)
            .opacity(show ? 1 : 0)
    }
}

/// Calls back on a middle click within its frame, leaving every other click
/// to the views it sits behind.
private struct MiddleClick: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> ClickView {
        ClickView()
    }

    func updateNSView(_ view: ClickView, context: Context) {
        view.action = action
    }

    final class ClickView: NSView {
        var action: (() -> Void)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .otherMouseUp) { [weak self] event in
                guard let self, event.buttonNumber == 2, event.window === window,
                      bounds.contains(convert(event.locationInWindow, from: nil)) else { return event }
                action?()
                return nil
            }
        }
    }
}
