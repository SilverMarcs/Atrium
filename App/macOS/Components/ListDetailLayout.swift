import SwiftUI

/// A list with the detail of what's picked in it beside it while the tabs
/// are expanded in the chat's place, the divider between them dragged to
/// size the list, past its least width to hide it, and a glass button in
/// the bottom corner across from the chat's hiding or showing it.
/// In the inspector they take turns, the detail pushed over the list and the
/// toolbar's back button (`StageTab.backToList`) going back. Not a split
/// view: its AppKit panes lose the tab strip's safe area and run under it.
struct ListDetailLayout<ListContent: View, DetailContent: View>: View {
    private static var animation: Animation { .smooth(duration: 0.25) }
    /// The least width the detail keeps beside a dragged list.
    private static var minimumDetailWidth: CGFloat { 320 }
    /// How wide the divider takes drags, straddling it.
    private static var handleThickness: CGFloat { 8 }
    /// How far past its least width the list is dragged to hide it.
    private static var hideDistance: CGFloat { 60 }

    /// In the inspector, whether the detail shows in the list's place.
    @Binding var showsDetail: Bool
    /// The list's least width beside the detail.
    let listWidth: CGFloat
    @ViewBuilder let list: ListContent
    @ViewBuilder let detail: DetailContent
    @Environment(AppModel.self) private var app
    @Environment(\.isStageExpanded) private var isExpanded
    /// The list's width as a drag began, and the width it had been given.
    @State private var dragStart: (width: CGFloat, saved: CGFloat?)?

    var body: some View {
        if isExpanded {
            GeometryReader { proxy in
                let width = currentListWidth(in: proxy.size.width)
                HStack(spacing: 0) {
                    if !app.isListColumnHidden {
                        list
                            .frame(width: width)
                            // Its last rows scroll clear of the corner button.
                            .safeAreaPadding(.bottom, ChatOverStageButton.size + ChatOverStageCard.margin)
                        Divider()
                            .overlay { resizeHandle(width: width, total: proxy.size.width) }
                            // Over the detail, which would otherwise take the handle's trailing half.
                            .zIndex(1)
                    }
                    detail
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .overlay(alignment: app.chatCorner.opposite.bottomCorner) {
                toggleButton
                    .padding(ChatOverStageCard.margin)
            }
        } else {
            NavigationStack {
                list
                    .navigationDestination(isPresented: $showsDetail) {
                        detail
                            // The inspector's toolbar has its own, beside the tab's items.
                            .navigationBarBackButtonHidden()
                    }
            }
        }
    }

    /// The dragged width every list shares, or a third of the space up to
    /// 320pt until one is dragged; never under the list's least width or
    /// over what leaves the detail its own.
    private func currentListWidth(in total: CGFloat) -> CGFloat {
        fitted(app.listColumnWidth ?? min(total / 3, 320), in: total)
    }

    private func fitted(_ width: CGFloat, in total: CGFloat) -> CGFloat {
        max(min(width, total - Self.minimumDetailWidth), listWidth)
    }

    /// Drags the divider; a double-click goes back to the default width.
    private func resizeHandle(width: CGFloat, total: CGFloat) -> some View {
        Color.clear
            .frame(width: Self.handleThickness)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            // In the window's space: the handle moves with the edge it drags.
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag in
                    let start = dragStart ?? (width, app.listColumnWidth)
                    dragStart = start
                    let proposed = start.width + drag.translation.width
                    if proposed < listWidth - Self.hideDistance {
                        // The handle goes with the list, ending the drag unended;
                        // shown again, the list is as wide as before the drag.
                        dragStart = nil
                        app.listColumnWidth = start.saved
                        withAnimation(Self.animation) { app.isListColumnHidden = true }
                        return
                    }
                    app.listColumnWidth = fitted(proposed, in: total)
                }
                .onEnded { _ in dragStart = nil })
            .onTapGesture(count: 2) {
                withAnimation(Self.animation) { app.listColumnWidth = nil }
            }
    }

    /// Hides or shows the list, in the corner across from the chat's button.
    private var toggleButton: some View {
        let title = app.isListColumnHidden ? "Show List" : "Hide List"
        return Button {
            withAnimation(Self.animation) { app.isListColumnHidden.toggle() }
        } label: {
            Image(systemName: "sidebar.left")
                .font(ChatOverStageButton.symbolFont)
                .stageCornerCircle()
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }
}
