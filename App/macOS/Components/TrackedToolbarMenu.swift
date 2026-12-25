import SwiftUI

/// A toolbar menu with a primary action keeps its initial items, including
/// checkmarks. Rebuild it as they change, but hold the menu steady while
/// it's open so an update can't close it under the pointer.
struct TrackedToolbarMenu<Value: Hashable, Control: View>: View {
    let value: Value
    @ViewBuilder let control: (Value) -> Control
    @State private var held: Value?

    var body: some View {
        let shown = held ?? value
        // A stack around the control loses the window's inactive styling.
        control(shown)
            .id(shown)
            .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { note in
                if (note.object as? NSMenu)?.supermenu == nil { held = value }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { note in
                if (note.object as? NSMenu)?.supermenu == nil { held = nil }
            }
    }
}
