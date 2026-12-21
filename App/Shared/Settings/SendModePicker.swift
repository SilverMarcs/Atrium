import SwiftUI

struct SendModePicker: View {
    @AppStorage(SendMode.key) private var sendMode = SendMode.steer

    var body: some View {
        Picker("Send mode", selection: $sendMode) {
            ForEach(SendMode.allCases) { mode in
                Text(mode.title).tag(mode)
            }
        }
    }
}
