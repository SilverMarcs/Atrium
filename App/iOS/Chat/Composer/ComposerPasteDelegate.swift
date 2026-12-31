import UIKit
import UniformTypeIdentifiers

/// Adapts native paste events to the same attachment decoder used on Mac.
/// UIKit inserts text results at the original selection and maintains undo.
final class ComposerPasteDelegate: NSObject, UITextPasteDelegate {
    private weak var composer: TaskComposer?

    init(composer: TaskComposer) {
        self.composer = composer
    }

    func configure(_ field: some UIView & UITextPasteConfigurationSupporting) {
        guard field.pasteDelegate !== self else { return }
        let originalTypes = field.pasteConfiguration?.acceptableTypeIdentifiers
            ?? [UTType.text.identifier, UTType.url.identifier]
        let attachmentTypes = [UTType.image.identifier, UTType.fileURL.identifier, UTType.data.identifier]
        field.pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers:
            originalTypes + attachmentTypes.filter { !originalTypes.contains($0) }
        )
        field.pasteDelegate = self
    }

    /// UIKit has resolved ordinary text and text files by this point.
    /// Keep its default concatenation and insertion for small pastes.
    func textPasteConfigurationSupporting(
        _ textPasteConfigurationSupporting: any UITextPasteConfigurationSupporting,
        combineItemAttributedStrings strings: [NSAttributedString],
        for textRange: UITextRange
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for string in strings { result.append(string) }
        if textRange.isEmpty, composer?.attachLargePaste(result.string) == true {
            return NSAttributedString()
        }
        return result
    }

    func textPasteConfigurationSupporting(
        _ textPasteConfigurationSupporting: any UITextPasteConfigurationSupporting,
        transform item: any UITextPasteItem
    ) {
        Task {
            do {
                guard let content = try await ComposerPasteContent.load(from: item.itemProvider) else {
                    item.setDefaultResult()
                    return
                }
                guard let composer else {
                    item.setNoResult()
                    return
                }
                if case .text(let text) = content {
                    item.setResult(string: text)
                } else {
                    try composer.receive(content)
                    item.setNoResult()
                }
            } catch {
                composer?.attachmentError = error.localizedDescription
                item.setNoResult()
            }
        }
    }
}
