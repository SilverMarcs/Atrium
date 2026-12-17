import SwiftUI

struct GeneralSettingsView: View {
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
                SendModePicker(showsSubtitle: false)
                TaskRowHostLabelPicker(title: "Host indicator", showsSubtitle: false)
            }

            Section("Editor") {
                Toggle("Wrap long lines", isOn: $editorWrapLines)
                DiffLayoutPicker()
            }
        }
        .formStyle(.grouped)
        .navigationTitle("General")
    }
}
