import SwiftMarkdownView
import SwiftUI
import UniformTypeIdentifiers

/// Saving a reply's images and videos from their menus, and dragging them to
/// other apps as their original files.
struct ReplyMediaActions: ViewModifier {
    @Environment(\.chatMedia) private var media

    func body(content: Content) -> some View {
        content
            .markdownImageDrag { [media] image in
                guard let media, let source = MediaSource(image.source) else { return nil }
                return Self.originalFile(of: source, from: media)
            }
            .markdownActions { target in
                guard let media, case .image(let image) = target,
                      let source = MediaSource(image.source), source.playback != .audio else { return [] }
                let ref = TaskRef(hostID: media.host.id, taskID: media.taskID)
                guard !MediaSaves.shared.saving(source, in: ref) else { return [] }
                return [MarkdownAction(source.playback == .video ? "Save Video" : "Save Image",
                                       systemImage: "square.and.arrow.down") {
                    MediaSaves.shared.start(source, in: ref, host: media.host)
                }]
            }
    }

    /// The file an image or video was shown from, or nil to drag the picture
    /// as shown when its name doesn't say what it is.
    private static func originalFile(of source: MediaSource, from media: ChatMedia) -> MarkdownImageFile? {
        // A web image's name may hold an encoded slash.
        let name = source.fileName.replacing("/", with: "-")
        guard let type = UTType(filenameExtension: (name as NSString).pathExtension),
              type.conforms(to: .image) || type.conforms(to: .movie) else { return nil }
        switch source {
        case .web(let url):
            guard url.scheme != "data" else { return nil }
            return MarkdownImageFile(name: name, contentType: type) { file in
                let (download, _) = try await URLSession.shared.download(from: url)
                try FileManager.default.moveItem(at: download, to: file)
            }
        case .host(let path):
            let host = media.host, taskID = media.taskID
            return MarkdownImageFile(name: name, contentType: type) { file in
                try await MediaFile.copyOriginal(to: file) { offset, length in
                    try await host.mediaRange(taskID: taskID, path: path, offset: offset, length: length)
                } progress: { _ in }
            }
        }
    }
}

/// The More menu counts saves that are still running or need attention.
/// Successful saves stay available briefly without adding to the badge.
struct SaveActivity {
    let items: [MediaSave]

    init(for ref: TaskRef) {
        items = MediaSaves.shared.items.filter { $0.ref == ref }
    }

    var count: Int { items.count { !$0.succeeded } }
    var title: String { count > 0 ? "Save Activity (\(count))" : "Save Activity" }
    var icon: String {
        if items.contains(where: { !$0.active && !$0.succeeded }) { return "exclamationmark.circle" }
        return count > 0 ? "square.and.arrow.down" : "checkmark.circle"
    }
}

struct SaveActivityDetails: View {
    let ref: TaskRef
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let saves = SaveActivity(for: ref).items
        let height = 56 + CGFloat(saves.count) * SaveRow.height
        VStack(spacing: 0) {
            Text("Save Activity")
                .font(.headline)
                .padding(.top, 20)
                .padding(.bottom, 8)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(saves) { save in
                        SaveRow(save: save)
                    }
                }
                .padding(.leading, 20)
                .padding(.trailing, 10)
                .padding(.bottom, 8)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        #if os(iOS)
        .presentationDetents([.height(min(320, height)), .medium, .large])
        .presentationDragIndicator(.visible)
        #else
        .frame(width: 330, height: min(400, height))
        #endif
        .onAppear { MediaSaves.shared.showDetails(for: ref) }
        .onDisappear { MediaSaves.shared.hideDetails(for: ref) }
        .onChange(of: saves.isEmpty, initial: true) { _, empty in
            if empty { dismiss() }
        }
    }
}

private struct SaveRow: View {
    #if os(iOS)
    static let height: CGFloat = 48
    #else
    static let height: CGFloat = 36
    #endif

    let save: MediaSave
    @Environment(HostDirectory.self) private var hosts

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: save.source.playback == .video ? "film" : "photo")
                .foregroundStyle(.primary.opacity(0.65))
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(save.name).lineLimit(1).truncationMode(.middle)
                if case .failed(let message) = save.phase {
                    Text(message).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 0) {
                switch save.phase {
                case .downloading:
                    if let fraction = save.fraction {
                        let percent = fraction.formatted(.percent.precision(.fractionLength(0)))
                        Text(percent).monospacedDigit().accessibilityLabel("Downloaded \(percent)")
                    } else {
                        Text("Downloading…")
                    }
                    cancelButton
                case .saving:
                    Text("Saving…")
                    ProgressView().controlSize(.small).frame(width: Self.height)
                #if os(macOS)
                case .saved(let url):
                    Text("Saved to Downloads")
                    action("Show \(url.lastPathComponent) in Finder", icon: "magnifyingglass") {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                #else
                case .saved:
                    Text("Saved to Photos")
                    Image(systemName: "checkmark").foregroundStyle(.green).frame(width: Self.height)
                #endif
                case .failed:
                    action("Retry \(save.name)", icon: "arrow.clockwise") {
                        MediaSaves.shared.start(save.source, in: save.ref, host: hosts.host(save.ref.hostID))
                    }
                    action("Dismiss \(save.name)", icon: "xmark") { MediaSaves.shared.remove(save) }
                }
            }
            .font(.subheadline)
            .foregroundStyle(.primary.opacity(0.7))
            .buttonStyle(.plain)
        }
        .frame(minHeight: Self.height)
    }

    private var cancelButton: some View {
        Button {
            MediaSaves.shared.remove(save)
        } label: {
            ZStack {
                Circle().stroke(.quaternary, lineWidth: 2)
                Circle().trim(from: 0, to: save.fraction ?? 1)
                    .stroke(.tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: "stop.fill").font(.system(size: 9)).foregroundStyle(.tint)
            }
            .frame(width: 20, height: 20)
            .frame(width: Self.height, height: Self.height)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Cancel \(save.name)")
        .help("Cancel download")
    }

    private func action(_ title: String, icon: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: icon)
                .frame(width: Self.height, height: Self.height)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
        .help(title)
    }
}
