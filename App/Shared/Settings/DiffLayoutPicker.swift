import SwiftUI

/// Settings' choice of how diffs show everywhere: unified or side by side,
/// the same choice diff toolbars switch.
struct DiffLayoutPicker: View {
    @AppStorage(DiffLayout.key) private var layout = DiffLayout.standard

    var body: some View {
        Picker(selection: $layout) {
            ForEach(DiffLayout.allCases) { layout in
                Text(layout.title).tag(layout)
            }
        } label: {
            Text("Diff layout")
        }
    }
}
