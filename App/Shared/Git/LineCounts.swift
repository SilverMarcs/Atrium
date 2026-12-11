import SwiftUI

/// "+12 −4", leaving out a side with nothing, on one line at its full width.
struct LineCounts: View {
    let added: Int
    let removed: Int

    var body: some View {
        Self.text(added: added, removed: removed)
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
    }

    /// The counts as one text, which a menu's title keeps the colors of.
    static func text(added: Int, removed: Int) -> Text {
        let (plus, minus) = parts(added: added, removed: removed)
        let parts = [plus.map { Text($0).foregroundStyle(.green) }, minus.map { Text($0).foregroundStyle(.red) }].compactMap(\.self)
        return parts.dropFirst().reduce(parts[0]) { Text("\($0) \($1)") }
    }

    /// The counts as plain strings, "+12 −3", for where text takes no colors.
    static func string(added: Int, removed: Int) -> String {
        let (plus, minus) = parts(added: added, removed: removed)
        return [plus, minus].compactMap(\.self).joined(separator: " ")
    }

    /// "+12" and "−3", each left out when it's zero, but "+0" when both are.
    private static func parts(added: Int, removed: Int) -> (added: String?, removed: String?) {
        (added > 0 || removed == 0 ? "+\(added)" : nil, removed > 0 ? "−\(removed)" : nil)
    }
}
