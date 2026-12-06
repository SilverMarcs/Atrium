import SwiftUI

extension Binding {
    /// Whether an optional is set, to present an alert while it is;
    /// dismissing the alert clears it.
    func isPresent<Wrapped>() -> Binding<Bool> where Value == Wrapped? {
        Binding<Bool>(get: { wrappedValue != nil }, set: { if !$0 { wrappedValue = nil } })
    }
}
