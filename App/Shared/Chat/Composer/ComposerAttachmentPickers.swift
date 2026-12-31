import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Presents the photo library, the camera on iPhone and iPad, and the file
/// importer for the composer's attachment menu. The composers show what's
/// attached so far themselves.
struct ComposerAttachmentPickers: ViewModifier {
    @Bindable var composer: TaskComposer
    @State private var selection: [PhotosPickerItem] = []

    func body(content: Content) -> some View {
        content
            .photosPicker(
                isPresented: $composer.isPickingPhotos,
                selection: $selection,
                maxSelectionCount: max(composer.remainingImageSlots, 1),
                matching: .images
            )
            .onChange(of: selection) { _, items in
                guard !items.isEmpty else { return }
                selection = []
                Task { await composer.attach(items) }
            }
            #if os(iOS)
            .fullScreenCover(isPresented: $composer.isTakingPhoto) {
                CameraPicker { data in
                    Task { await composer.attach([data]) }
                }
                .ignoresSafeArea()
            }
            #endif
            .fileImporter(
                isPresented: $composer.isImportingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls):
                    Task { await composer.attach(contentsOf: urls) }
                case .failure(let error):
                    composer.attachmentError = error.localizedDescription
                }
            }
    }
}

extension View {
    /// Lets the composer's attachment menu pick images and files.
    func composerAttachmentPickers(_ composer: TaskComposer) -> some View {
        modifier(ComposerAttachmentPickers(composer: composer))
    }
}
