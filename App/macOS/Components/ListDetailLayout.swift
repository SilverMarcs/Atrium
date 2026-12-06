import SwiftUI

/// Whether a tab's list and the detail of what's picked in it show side by
/// side or take turns.
struct ListDetailState {
    /// Too narrow for the list and the detail side by side, as the
    /// inspector is at first.
    var isNarrow = true
    /// While narrow, the detail shows in place of the list.
    var showsDetail = false

    /// Whether the detail is on screen.
    var isDetailOnScreen: Bool { !isNarrow || showsDetail }
}

/// A list with the detail of what's picked in it beside it, the list taking
/// a third of the width within bounds. Too narrow for both, they take turns,
/// a back button over the detail going back to the list. Not a split view:
/// its AppKit panes lose the tab strip's safe area and run under it.
struct ListDetailLayout<ListContent: View, DetailContent: View>: View {
    @Binding var state: ListDetailState
    /// The back button's title, naming the list.
    let backTitle: String
    /// The list's least width beside the detail.
    let listWidth: CGFloat
    @ViewBuilder let list: ListContent
    @ViewBuilder let detail: DetailContent

    /// The detail's least width beside the list.
    private static var detailWidth: CGFloat { 300 }

    var body: some View {
        ZStack {
            if !state.isNarrow {
                columns
            } else if state.showsDetail {
                detail
                    .safeAreaBar(edge: .top) {
                        HStack {
                            Button(backTitle, systemImage: "chevron.left") { state.showsDetail = false }
                                .buttonStyle(.borderless)
                                .help("Back to \(backTitle)")
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                    }
            } else {
                list
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < listWidth + Self.detailWidth } action: { state.isNarrow = $0 }
    }

    private var columns: some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                list
                    .frame(width: min(max(proxy.size.width / 3, listWidth), 320))
                Divider()
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
