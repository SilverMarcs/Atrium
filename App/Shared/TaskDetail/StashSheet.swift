import SwiftUI

struct StashSheet: View {
    let composer: TaskComposer
    @Environment(\.dismiss) private var dismiss
    private let stash = PromptStash.shared

    var body: some View {
        NavigationStack {
            Group {
                if stash.entries.isEmpty {
                    ContentUnavailableView("Stash Is Empty", systemImage: "tray", description: Text(stash.warning ?? emptyHint))
                } else {
                    List {
                        Section {
                            ForEach(stash.entries) { entry in
                                row(entry)
                            }
                        } footer: {
                            Text("Available across chats on this device.")
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Prompt Stash")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
            .alert("Couldn’t Update Stash", isPresented: Bindable(composer).stashError.isPresent()) {
                Button("OK") { composer.stashError = nil }
            } message: {
                Text(composer.stashError ?? "")
            }
        }
        #if os(macOS)
        .frame(width: 480, height: 420)
        #else
        .presentationDetents([.medium, .large])
        #endif
    }

    private var emptyHint: String {
        #if os(macOS)
        "Press ⌘S to save a prompt for another chat on this Mac."
        #else
        "Choose Stash Prompt in the attachment menu to save a prompt for another chat on this device."
        #endif
    }

    private func row(_ entry: StashedPrompt) -> some View {
        HStack(spacing: 12) {
            Button {
                Task { if await composer.restore(entry) { dismiss() } }
            } label: {
                HStack {
                    Text(entry.title)
                        .lineLimit(4)
                        .foregroundStyle(entry.hasText ? .primary : .secondary)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    ForEach(entry.attachments.prefix(3)) { image in
                        if let data = image.data {
                            PromptImageThumbnail(data: data, size: 32)
                        }
                    }
                }
                .frame(minHeight: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Move to Composer")
            .disabled(composer.messageEdit != nil)
            Button("Delete", systemImage: "trash", role: .destructive) {
                Task {
                    do { try await stash.remove(entry.id) }
                    catch { composer.stashError = error.localizedDescription }
                }
            }
            .buttonStyle(.borderless)
            .labelStyle(.iconOnly)
        }
        .padding(.vertical, 4)
    }
}

extension StashedPrompt {
    var hasText: Bool { !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var title: String {
        hasText ? prompt.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces) : imageCount
    }
    var imageSummary: String? { hasText && !attachments.isEmpty ? imageCount : nil }
    private var imageCount: String { attachments.count == 1 ? "1 image" : "\(attachments.count) images" }
}
