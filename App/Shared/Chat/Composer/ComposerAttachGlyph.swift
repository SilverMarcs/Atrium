import SwiftUI

/// The attachment button's +, which turns into the stash's note for a
/// moment when a draft is put aside, to show where it went.
struct ComposerAttachGlyph: View {
    let composer: TaskComposer
    @State private var showsStash = false

    var body: some View {
        Image(systemName: showsStash ? "note.text" : "plus")
            .contentTransition(.symbolEffect(.replace))
            .symbolEffect(.bounce, value: showsStash)
            .onChange(of: composer.feedback) { _, feedback in
                if feedback?.kind == .stash { showsStash = true }
            }
            .task(id: showsStash) {
                guard showsStash else { return }
                try? await Task.sleep(for: .seconds(1.2))
                showsStash = false
            }
    }
}
