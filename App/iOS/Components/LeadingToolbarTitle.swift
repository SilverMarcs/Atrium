import SwiftUI

/// Puts the inline title at the leading edge where the system supports it
/// (iOS 27.2+); earlier versions keep it centered.
struct LeadingToolbarTitle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 27.2, *) {
            content.toolbarTitleAlignment(.leading)
        } else {
            content
        }
    }
}
