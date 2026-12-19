import SwiftUI

struct GeneralSettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Form {
            Section {
                TaskRowHostLabelPicker(title: "Host indicator")
            }

            Section {
                if let failure = app.t3.failure {
                    LabeledContent(failure) {
                        Button("Try Again") { app.t3.connect() }
                    }
                } else {
                    Button("Open T3 Settings…") { openWindow(id: "t3-settings") }
                        .disabled(app.t3.version == nil)
                }
            }
        }
        .formStyle(.grouped)
    }
}
