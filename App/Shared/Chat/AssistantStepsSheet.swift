import SwiftUI

/// T3 keeps expanded history in the thread. This sheet holds just the rows it displays.
struct AssistantStepsSheet: View {
    let foldID: String
    @Environment(\.chatMedia) private var chat
    @Environment(\.dismiss) private var dismiss
    @State private var result: Result<[TranscriptBlock], Error>?
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            content
                .task(id: attempt) { await load() }
                .navigationTitle("Steps")
                #if os(iOS)
                .toolbarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .close) {
                        Button(role: .close) { dismiss() }
                    }
                }
        }
        #if os(macOS)
        .frame(width: 480, height: 480)
        #else
        .presentationDetents([.medium, .large])
        #endif
    }

    @ViewBuilder
    private var content: some View {
        switch result {
        case nil:
            ProgressView("Loading Steps…")
        case .failure(let error):
            ContentUnavailableView {
                Label("Couldn’t Load Steps", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error.localizedDescription)
            } actions: {
                Button("Try Again") { attempt += 1 }
            }
        case .success(let steps):
            List(steps) { step in
                AssistantStepRow(step: step)
                    .listRowSeparator(.hidden, edges: .top)
                    .listRowSeparator(.visible, edges: .bottom)
            }
            .listStyle(.inset)
        }
    }

    private func load() async {
        result = nil
        do {
            guard let chat else { throw HostClientError.notConnected }
            let reply = try await chat.host.request(.loadSteps(taskID: chat.taskID, foldID: foldID))
            guard case .steps(let blocks) = reply else { throw HostClientError.unexpectedReply }
            if !Task.isCancelled { result = .success(blocks) }
        } catch {
            if !Task.isCancelled { result = .failure(error) }
        }
    }
}
