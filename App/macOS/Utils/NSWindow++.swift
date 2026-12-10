import AppKit

extension NSWindow {
    /// Asks, in a sheet, whether the user takes what the chat's agent is
    /// using, such as a page or a simulator, from it; `take` runs if so.
    func askToTakeControl(of thing: String, then take: @escaping () -> Void) {
        // One question at a time: what the user does meanwhile goes nowhere.
        guard attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "The agent is using this \(thing)"
        alert.informativeText = "Take control to use it yourself. The agent is told and leaves it alone for the rest of its turn."
        alert.addButton(withTitle: "Take Control")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: self) { response in
            if response == .alertFirstButtonReturn { take() }
        }
    }
}
