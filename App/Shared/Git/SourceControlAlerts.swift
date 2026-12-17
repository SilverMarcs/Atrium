import SwiftUI

/// Presents what a project's source control asks to confirm, and its errors.
private struct SourceControlAlerts: ViewModifier {
    let source: SourceControl

    func body(content: Content) -> some View {
        let prompt = source.prompt
        content
            .alert(
                prompt?.title ?? "",
                isPresented: Binding(get: { source.prompt != nil }, set: { if !$0 { source.prompt = nil } }),
                presenting: prompt
            ) { prompt in
                Button(prompt.confirmTitle, role: prompt.isDestructive ? .destructive : nil) {
                    Task { await source.confirm(prompt) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { prompt in
                Text(prompt.message)
            }
            .alert(
                "Source Control",
                isPresented: Binding(get: { source.errorMessage != nil }, set: { if !$0 { source.errorMessage = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(source.errorMessage ?? "")
            }
    }
}

extension View {
    /// Presents what `source` asks to confirm, and its errors.
    func sourceControlAlerts(_ source: SourceControl) -> some View {
        modifier(SourceControlAlerts(source: source))
    }
}

/// Commits whole files from a fixed snapshot of the checkout.
struct CommitChangesView: View {
    @Environment(\.dismiss) private var dismiss
    let source: SourceControl
    let status: GitRepositoryStatus
    @State private var selection: Set<String>
    @State private var failure: String?

    init(source: SourceControl, status: GitRepositoryStatus) {
        self.source = source
        self.status = status
        _selection = State(initialValue: Set(status.files.map(\.id)))
    }

    private var checkout: URL { status.repositoryRootURL }

    private var message: String {
        source.commitMessages[checkout, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Commit to \(status.shownBranch)")
                .font(.headline)
            TextField("Commit message", text: Binding(
                get: { source.commitMessages[checkout, default: ""] },
                set: { source.commitMessages[checkout] = $0 }
            ), axis: .vertical)
                .lineLimit(3...8)
                .textFieldStyle(.roundedBorder)
            Text("Each selected file includes all its changes, even if only some are staged.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("\(selection.count) of \(status.files.count) files selected")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                if selection.count == status.files.count {
                    Button("Deselect All") { selection.removeAll() }
                } else {
                    Button("Select All") { selection = Set(status.files.map(\.id)) }
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(status.files) { file in
                        Toggle(isOn: Binding(
                            get: { selection.contains(file.id) },
                            set: { if $0 { selection.insert(file.id) } else { selection.remove(file.id) } }
                        )) {
                            Text(file.repositoryRelativePath)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
            }
            #if os(macOS)
            .frame(height: min(240, CGFloat(status.files.count) * 26))
            #endif
            if let failure {
                Text(failure).font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if source.isBusy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(selection.count == status.files.count ? "Commit All" : "Commit Selected") {
                    Task { await commit() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!status.canCommit || message.isEmpty || selection.isEmpty)
            }
        }
        .padding()
        #if os(macOS)
        .frame(width: 380)
        #endif
        .disabled(source.isBusy)
        .interactiveDismissDisabled(source.isBusy)
    }

    private func commit() async {
        guard !source.isBusy, !message.isEmpty, !selection.isEmpty else { return }
        let files = status.files.filter { selection.contains($0.id) }
        do {
            guard try await source.commit(message: message, files: files, in: status) else { return }
            source.commitMessages[checkout] = nil
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }
}
