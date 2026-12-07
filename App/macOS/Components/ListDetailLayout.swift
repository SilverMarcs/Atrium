import SwiftUI

/// A list with the detail of what's picked in it beside it, the list taking
/// a third of the width within bounds, while the tabs are expanded in the
/// chat's place. In the inspector they take turns, the detail pushed over
/// the list and the toolbar's back button (`StageTab.backToList`) going
/// back. Not a split view: its AppKit panes lose the tab strip's safe area
/// and run under it.
struct ListDetailLayout<ListContent: View, DetailContent: View>: View {
    /// In the inspector, whether the detail shows in the list's place.
    @Binding var showsDetail: Bool
    /// The list's least width beside the detail.
    let listWidth: CGFloat
    @ViewBuilder let list: ListContent
    @ViewBuilder let detail: DetailContent
    @Environment(\.isStageExpanded) private var isExpanded

    var body: some View {
        if isExpanded {
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    list
                        .frame(width: min(max(proxy.size.width / 3, listWidth), 320))
                    Divider()
                    detail
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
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
}
