import SwiftUI
import UniformTypeIdentifiers

/// Makes the conversation and its composer one attachment drop region, and
/// says why anything dropped, pasted or picked couldn't be attached.
struct ComposerDropHandler: ViewModifier {
    let composer: TaskComposer
    var isEnabled = true
    let receive: @MainActor (ComposerPasteContent) throws -> Void

    func body(content: Content) -> some View {
        content
            .onDrop(of: Self.types, isTargeted: nil, perform: handleDrop)
            .alert("Couldn’t Attach Item", isPresented: Binding(
                get: { composer.attachmentError != nil },
                set: { if !$0 { composer.attachmentError = nil } }
            )) {
                Button("OK") { composer.attachmentError = nil }
            } message: {
                Text(composer.attachmentError ?? "")
            }
    }

    #if os(iOS)
    /// Files from other apps come as their data, without a URL.
    private static let types: [UTType] = [.image, .fileURL, .data]
    #else
    private static let types: [UTType] = [.image, .fileURL]
    #endif

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard isEnabled else { return false }
        let transfers = providers.compactMap { ComposerPasteContent.beginLoading(from: $0) }
        guard !transfers.isEmpty else { return false }
        Task {
            // All provider requests have started; apply results in drop order.
            for transfer in transfers {
                do {
                    if let attachment = try await transfer.value {
                        try receive(attachment)
                    }
                } catch {
                    composer.attachmentError = error.localizedDescription
                }
            }
        }
        return true
    }
}

extension View {
    /// Drops into the composer's draft. A drop that lands after the edit it
    /// started over has been submitted or cancelled is discarded.
    func composerDropHandler(_ composer: TaskComposer, isEnabled: Bool = true) -> some View {
        let editing = composer.messageEdit
        return modifier(ComposerDropHandler(composer: composer, isEnabled: isEnabled && editing?.isSubmitting != true) { content in
            guard composer.messageEdit === editing, editing?.isSubmitting != true else { return }
            try composer.receive(content)
        })
    }
}
