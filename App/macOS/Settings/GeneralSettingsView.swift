import SwiftUI

struct GeneralSettingsView: View {
    @AppStorage(SendMode.key) private var sendMode = T3ComposerDefaults.followUpBehavior
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @AppStorage(EditorWrapLines.key) private var editorWrapLines = EditorWrapLines.default
    @AppStorage(ChatFontSize.key) private var chatFontSize = ChatFontSize.default

    var body: some View {
        Form {
            Section {
                LabeledContent("Font size") {
                    HStack {
                        Slider(value: $chatFontSize, in: ChatFontSize.min...ChatFontSize.max, step: ChatFontSize.step)
                        Text(chatFontSize, format: .number.precision(.fractionLength(1)))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 28, alignment: .trailing)
                    }
                }
                .contextMenu {
                    Button("Reset Font Size") { chatFontSize = ChatFontSize.default }
                        .disabled(chatFontSize == ChatFontSize.default)
                }
            }

            Section {
                Picker("Send mode", selection: $sendMode) {
                    ForEach(SendMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                TaskRowHostLabelPicker(title: "Host indicator")
            }

            Section("Editor") {
                Toggle("Wrap long lines", isOn: $editorWrapLines)
                DiffLayoutPicker()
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
