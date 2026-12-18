import SwiftUI

/// Attach an image or move a prompt between the composer and T3's stash.
struct ComposerAttachmentMenu<MenuLabel: View>: View {
    @Environment(TaskComposer.self) private var composer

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
            Divider()
            if composer.hasContent && composer.messageEdit == nil {
                Button("Stash Prompt", systemImage: "tray.and.arrow.down") { composer.addToStash() }
            }
            if PromptStash.shared.entries.isEmpty {
                Button("Stash", systemImage: "note.text") { composer.isShowingStash = true }
            } else {
                stashMenu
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
    private var stashMenu: some View {
        Menu {
            ForEach(PromptStash.shared.entries.prefix(Self.menuDraftLimit)) { draft in
                Button {
                    Task { await composer.restore(draft) }
                } label: {
                    // Its text, then its images.
                    MenuItemLabel(text: draft.title, detail: draft.imageSummary,
                                  icon: Image(systemName: draft.hasText ? "text.alignleft" : "photo"))
                }
                .disabled(composer.messageEdit != nil)
            }
            Divider()
            Button("Show All", systemImage: "list.bullet") {
                composer.isShowingStash = true
            }
        } label: {
            Label("Stash", systemImage: "note.text")
        }
    }

    /// The newest drafts the menu lists; Show All opens the rest in the sheet.
    private static var menuDraftLimit: Int { 5 }
}
