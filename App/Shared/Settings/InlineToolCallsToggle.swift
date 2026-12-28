import SwiftUI

struct InlineToolCallsToggle: View {
    static let key = "showToolCallsInline"
    @AppStorage(Self.key) private var showInline = false

    var body: some View {
        Toggle("Show tool calls inline", isOn: $showInline)
    }
}
