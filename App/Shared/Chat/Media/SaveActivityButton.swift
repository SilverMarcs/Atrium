import SwiftMarkdownView
import SwiftUI

struct SaveMediaMenu: ViewModifier {
    @Environment(\.chatMedia) private var media

    func body(content: Content) -> some View {
        content.markdownActions { target in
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
}

struct SaveActivityButton: View {
    let ref: TaskRef
    @State private var presented = false
    private var saves: [MediaSave] { MediaSaves.shared.items.filter { $0.ref == ref } }

    var body: some View {
        let active = saves.filter(\.active)
        Button { presented.toggle() } label: {
            if active.isEmpty {
                if saves.contains(where: { !$0.succeeded }) {
                    Image(systemName: "exclamationmark.circle")
                } else {
                    Image(systemName: "checkmark.circle")
                }
            } else {
                let values = active.compactMap(\.fraction)
                ZStack {
                    if values.count == active.count || active.count > 1 {
                        Circle().stroke(.tertiary, lineWidth: 2)
                        Circle().trim(from: 0, to: values.reduce(0, +) / Double(active.count))
                            .stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    } else {
                        ProgressView().controlSize(.small)
                    }
                    if active.count > 1 {
                        Text(active.count.formatted()).font(.caption2.bold()).minimumScaleFactor(0.6)
                    }
                }
                .frame(width: 18, height: 18)
            }
        }
        .accessibilityLabel("Save Activity")
        .accessibilityValue(active.isEmpty ? (saves.allSatisfy(\.succeeded) ? "Saved" : "Save failed") : "\(active.count) in progress")
        #if os(iOS)
        .sheet(isPresented: $presented) {
            details
                .presentationDetents([.height(min(320, 76 + CGFloat(saves.count) * 78)), .medium, .large])
                .presentationDragIndicator(.visible)
        }
        #else
        .help("Save Activity")
        .popover(isPresented: $presented) {
            details.frame(width: 330, height: min(400, 60 + CGFloat(saves.count) * 68))
        }
        #endif
    }

    private var details: some View {
        VStack(spacing: 0) {
            Text("Activity").font(.headline).padding()
            ScrollView {
                VStack(spacing: 18) {
                    ForEach(saves) { save in
                        SaveRow(save: save)
                    }
                }
                .padding(.horizontal)
                .padding(.bottom)
                .onAppear { MediaSaves.shared.showDetails(for: ref) }
                .onDisappear { MediaSaves.shared.hideDetails(for: ref) }
            }
        }
        .padding(.top, 6)
    }
}

private struct SaveRow: View {
    let save: MediaSave
    @Environment(HostDirectory.self) private var hosts

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: save.source.playback == .video ? "film" : "photo")
                .foregroundStyle(.secondary).frame(width: 24)
            VStack(alignment: .leading, spacing: 4) {
                Text(save.name).lineLimit(1).truncationMode(.middle)
                Group {
                    switch save.phase {
                    case .downloading:
                        if let fraction = save.fraction {
                            Text("Downloading · \(fraction.formatted(.percent.precision(.fractionLength(0))))").monospacedDigit()
                            ProgressView(value: fraction).progressViewStyle(.linear)
                        } else {
                            Text("Downloading…")
                        }
                    case .saving:
                        Text("Saving…")
                    case .saved:
                        #if os(iOS)
                        Text("Saved to Photos")
                        #else
                        Text("Saved to Downloads")
                        #endif
                    case .failed(let message):
                        Text(message).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            switch save.phase {
            case .downloading:
                Button("Cancel \(save.name)", systemImage: "xmark.circle.fill") { MediaSaves.shared.remove(save) }
            case .saving:
                ProgressView().controlSize(.small)
            #if os(macOS)
            case .saved(let url):
                Button("Show \(url.lastPathComponent) in Finder", systemImage: "magnifyingglass") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }.help("Show in Finder")
            #else
            case .saved:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            #endif
            case .failed:
                Button("Retry \(save.name)", systemImage: "arrow.clockwise") {
                    MediaSaves.shared.start(save.source, in: save.ref, host: hosts.host(save.ref.hostID))
                }
                Button("Dismiss \(save.name)", systemImage: "xmark.circle.fill") { MediaSaves.shared.remove(save) }
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
    }
}
