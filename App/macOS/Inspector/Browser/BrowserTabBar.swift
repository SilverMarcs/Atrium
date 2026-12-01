import SwiftUI

/// A chat's browser tabs as a row of capsules, as the app's terminal tabs once
/// were, with a button for a new tab after them. Hovering a tab shows its
/// close button; dragging one sideways moves it; the agent's tab shows
/// sparkles while it works. Given an address bar, the shown tab is that bar,
/// wider than the rest, as Safari's compact tabs are; otherwise the tabs
/// share the width.
struct BrowserTabBar<Address: View>: View {
    let tabs: BrowserTabs
    let newTab: () -> Void
    /// Shows the address bar as the shown tab.
    let inline: Bool
    @ViewBuilder let address: Address
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered: ObjectIdentifier?
    @State private var hoveredClose: ObjectIdentifier?
    /// The tab being dragged, where it started and how far it has gone.
    @State private var drag: (id: ObjectIdentifier, startX: CGFloat, translation: CGFloat)?

    private static var separatorWidth: CGFloat { 5 }
    /// The least the address bar takes as the shown tab, and the most any other tab takes beside it.
    private static var addressWidth: CGFloat { 320 }
    private static var maximumInlineTabWidth: CGFloat { 180 }
    private static var space: String { "browserTabs" }

    var body: some View {
        HStack(spacing: 5) {
            strip
            Button("New Tab", systemImage: "plus", action: newTab)
                .labelStyle(.iconOnly)
                .help("New Tab")
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
        }
        .animation(.default, value: tabs.tabs.count)
    }

    private var strip: some View {
        GeometryReader { proxy in
            let widths = widths(in: proxy.size.width)
            let xs = positions(of: widths)
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(tabs.tabs.enumerated(), id: \.element.id) { index, tab in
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
        .frame(height: 26)
        .padding(.top, 2)
        .padding(.horizontal, 2)
        .background(Capsule().fill(colorScheme == .dark ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.fill.secondary)))
    }

    /// Each tab's width: all alike, or with the address bar wider than the rest.
    private func widths(in total: CGFloat) -> [CGFloat] {
        let count = tabs.tabs.count
        let room = total - CGFloat(max(count - 1, 0)) * Self.separatorWidth
        // A lone tab takes the whole row, however narrow the inspector.
        if count == 1 { return [room] }
        guard inline, let selected = tabs.selected else {
            return Array(repeating: max(room / CGFloat(max(count, 1)), inline ? Self.addressWidth : 90), count: count)
        }
        let other = min(Self.maximumInlineTabWidth, max(90, (room - Self.addressWidth) / CGFloat(count - 1)))
        let shown = max(Self.addressWidth, room - other * CGFloat(count - 1))
        return tabs.tabs.map { $0 === selected ? shown : other }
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
    private func item(_ tab: AgentBrowser, index: Int, widths: [CGFloat], xs: [CGFloat]) -> some View {
        let id = ObjectIdentifier(tab)
        let width = widths[index]
        Group {
            if inline, tabs.selected === tab {
                address
                    .frame(width: width)
            } else {
                capsule(tab, width: width)
                    .offset(x: drag.map { $0.id == id ? $0.startX + $0.translation - xs[index] : 0 } ?? 0)
                    .zIndex(drag?.id == id ? 1 : 0)
                    .simultaneousGesture(dragGesture(tab, index: index, widths: widths, xs: xs))
            }
        }
        .overlay(alignment: .leading) {
            if hovered == id {
                Button("Close Tab", systemImage: "xmark") {
                    hovered = nil
                    hoveredClose = nil
                    tabs.close(tab)
                }
                    .labelStyle(.iconOnly)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(hoveredClose == id ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear)))
                    .contentShape(.circle)
                    .buttonStyle(.plain)
                    .onHover { hoveredClose = $0 ? id : (hoveredClose == id ? nil : hoveredClose) }
                    .padding(.leading, 6)
            }
        }
        .onHover { hovered = $0 ? id : (hovered == id ? nil : hovered) }
    }

    private func capsule(_ tab: AgentBrowser, width: CGFloat) -> some View {
        let isSelected = tabs.selected === tab
        return Button {
            tabs.selected = tab
        } label: {
            HStack(spacing: 0) {
                Color.clear.frame(width: 10, height: 10)
                Text(tab.tabTitle)
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity)
                indicator(for: tab)
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 10)
            .frame(width: width)
            .background(
                Capsule()
                    .fill(background(isSelected: isSelected, isHovered: hovered == ObjectIdentifier(tab)))
                    .strokeBorder(isSelected && colorScheme == .dark ? AnyShapeStyle(.separator) : AnyShapeStyle(.clear), lineWidth: 1)
            )
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .help(tab.url?.absoluteString ?? "New Tab")
    }

    /// Moves the tab as it's dragged past the middle of another.
    private func dragGesture(_ tab: AgentBrowser, index: Int, widths: [CGFloat], xs: [CGFloat]) -> some Gesture {
        let id = ObjectIdentifier(tab)
        return DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.space))
            .onChanged { value in
                let startX = drag.flatMap { $0.id == id ? $0.startX : nil } ?? xs[index]
                drag = (id, startX, value.translation.width)
                let middle = startX + value.translation.width + widths[index] / 2
                let target = tabs.tabs.indices.filter { $0 != index && xs[$0] + widths[$0] / 2 < middle }.count
                if target != index {
                    withAnimation(.snappy(duration: 0.18)) { tabs.move(tab, to: target) }
                }
            }
            .onEnded { _ in
                withAnimation(.snappy(duration: 0.18)) { drag = nil }
            }
    }

    /// The agent's sparkles while it uses the tab, else a spinner while the page loads.
    private func indicator(for tab: AgentBrowser) -> some View {
        Group {
            if tab.isAgentUsing {
                Image(systemName: "sparkles")
                    .font(.caption2)
                    .foregroundStyle(.yellow)
                    .help("The agent is using this tab")
            } else if tab.isLoading {
                ProgressView()
                    .controlSize(.mini)
            } else {
                Color.clear
            }
        }
        .frame(width: 12, height: 12)
    }

    private func background(isSelected: Bool, isHovered: Bool) -> AnyShapeStyle {
        if isSelected {
            return colorScheme == .dark ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.background.secondary)
        }
        return isHovered ? AnyShapeStyle(.quinary) : AnyShapeStyle(.clear)
    }

    /// A line between two tabs, unless either is the selected one.
    private func separator(before index: Int) -> some View {
        let show = tabs.selected !== tabs.tabs[index - 1] && tabs.selected !== tabs.tabs[index]
        return Rectangle()
            .fill(.separator)
            .frame(width: 1, height: 16)
            .padding(.horizontal, 2)
            .opacity(show ? 1 : 0)
    }
}

extension BrowserTabBar where Address == EmptyView {
    /// Tabs sharing the width, over an address bar of their own.
    init(tabs: BrowserTabs, newTab: @escaping () -> Void) {
        self.init(tabs: tabs, newTab: newTab, inline: false) { EmptyView() }
    }
}

extension AgentBrowser {
    /// What its tab says: the page's title, else where it is.
    var tabTitle: String {
        if !title.isEmpty { return title }
        return url?.host() ?? url?.lastPathComponent ?? "New Tab"
    }
}
