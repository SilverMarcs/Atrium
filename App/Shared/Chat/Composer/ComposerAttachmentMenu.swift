import SwiftUI

/// Attaches images to the prompt, beside the composer, and brings back
/// drafts from the project's scratchpad, the only way to its sheet. The pickers it opens are presented
/// by `ComposerAttachmentPickers`.
struct ComposerAttachmentMenu<MenuLabel: View>: View {
    @Environment(TaskComposer.self) private var composer

    let item: HostTask?
    @ViewBuilder let label: MenuLabel

    var body: some View {
        Menu {
            Group {
                Button("Photo Library", systemImage: "photo.on.rectangle") {
                    composer.isPickingPhotos = true
                }
                #if os(iOS)
                Button("Camera", systemImage: "camera") {
                    composer.isTakingPhoto = true
                }
                .disabled(!CameraPicker.isAvailable)
                #else
                Divider()
                Button("Attach Images", systemImage: "paperclip") {
                    composer.isImportingFiles = true
                }
                #endif
            }
            .disabled(composer.remainingImageSlots == 0)
            if let item, item.task.workspaceID != nil {
                Divider()
                if item.scratchpad.isEmpty {
                    Button("Scratchpad", systemImage: "note.text") {
                        composer.isShowingScratchpad = true
                    }
                } else {
                    scratchpadMenu(item)
                }
            }
        } label: {
            label
        }
        #if os(macOS)
        .menuStyle(.button)
        #endif
        .menuIndicator(.hidden)
    }

    /// The newest drafts to restore, then Show All for the sheet.
    private func scratchpadMenu(_ item: HostTask) -> some View {
        Menu {
            ForEach(item.scratchpad.prefix(Self.menuDraftLimit)) { draft in
                Button {
                    composer.restore(draft, from: item)
                } label: {
                    // Its text, then its images.
                    MenuItemLabel(text: draft.title, detail: draft.imageSummary,
                                  icon: Image(systemName: draft.hasText ? "text.alignleft" : "photo"))
                }
            }
            Divider()
            Button("Show All", systemImage: "list.bullet") {
                composer.isShowingScratchpad = true
            }
        } label: {
            Label("Scratchpad", systemImage: "note.text")
        }
    }

    /// The newest drafts the menu lists; Show All opens the rest in the sheet.
    private static var menuDraftLimit: Int { 5 }
}
