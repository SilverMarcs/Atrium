import SwiftUI

/// A changed file as source control lists it: its name over its folder,
/// its change as a badge, and the lines it adds and removes when known.
struct ChangedFileLabel: View {
    let file: GitChangedFile

    var body: some View {
        HStack(spacing: 8) {
            Label {
                Text(file.name)
                    .lineLimit(1)
                if let parent {
                    Text(parent)
                        .truncationMode(.middle)
                        .lineLimit(1)
                }
            } icon: {
                GitChangeBadge(kind: file.kind)
            }
            Spacer(minLength: 0)
            if let lines = file.lines {
                LineCounts(added: lines.added, removed: lines.removed)
                    .font(.footnote)
            }
        }
    }

    private var parent: String? {
        let directory = (file.repositoryRelativePath as NSString).deletingLastPathComponent
        return directory.isEmpty ? nil : directory
    }
}
