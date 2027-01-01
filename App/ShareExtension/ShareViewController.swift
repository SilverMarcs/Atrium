import Intents
import SwiftUI
import UIKit

/// The extension's principal class, which only hosts `ShareView` and reports
/// back to the share sheet.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        // Swiping the sheet away mid-send would leave the host unsure what arrived.
        isModalInPresentation = true
        let host = UIHostingController(rootView: ShareView(model: makeModel()))
        // The app that opened the share sheet tints its views otherwise.
        host.view.tintColor = UIColor(resource: .accent)
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }

    private func makeModel() -> ShareModel {
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        return ShareModel(
            providers: items.flatMap { $0.attachments ?? [] },
            // The chat picked from the share sheet's suggestions row.
            suggestedConversation: (extensionContext?.intent as? INSendMessageIntent)?.conversationIdentifier,
            complete: { [weak self] in
                self?.extensionContext?.completeRequest(returningItems: nil)
            },
            cancel: { [weak self] in
                self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
            }
        )
    }
}
