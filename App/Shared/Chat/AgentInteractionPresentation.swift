import SwiftUI

/// Presents the oldest pending request and keeps it available after dismissing
/// it. An approval is a native alert naming what the agent wants to do; a
/// question opens a sheet to answer it in. A request only the agent's own
/// interface can answer offers to open it in a terminal, where that's possible.
///
/// Closing a question's sheet sets it aside rather than declining it, so the
/// chat can be read first. Its answer so far stays for when it opens again,
/// from the toolbar or from the chat's footer.
struct AgentInteractionPresentation: ViewModifier {
    let requests: [AgentInteraction]
    /// Answers in progress, kept by the task's composer so they outlive this view.
    @Binding var drafts: [AgentInteraction.ID: [AgentQuestionDraft]]
    let respond: (AgentInteraction, AgentDecision) async throws -> Void
    var openTerminal: (() -> Void)?
    var canPresent = true
    var prepareToPresent: () -> Void = {}
    @State private var presented: AgentInteraction?
    @State private var alerted: AgentInteraction?
    @State private var deferredIDs: Set<AgentInteraction.ID> = []
    @State private var detent = AgentInteractionSheet.defaultDetent
    @State private var error: String?

    func body(content: Content) -> some View {
        content
            .toolbar {
                if presented == nil, let request = requests.first {
                    ToolbarItem {
                        Button(request.kind.reviewLabel, systemImage: request.kind.symbolName) { review(request) }
                            .disabled(!canPresent)
                    }
                }
            }
            // A parent request can temporarily move ahead of a deferred subagent.
            .onChange(of: requests.map(\.id)) { _, ids in
                deferredIDs.formIntersection(ids)
                drafts = drafts.filter { ids.contains($0.key) }
            }
            .onChange(of: requests.first, initial: true) { _, _ in presentIfNeeded() }
            .onChange(of: canPresent) { _, available in
                if available { presentIfNeeded() }
            }
            .environment(\.agentRequestReview, requests.first.map { request in
                AgentRequestReview(kind: request.kind, isEnabled: canPresent) { review(request) }
            })
            // Only the user closes a sheet through its binding, which sets the
            // request aside. An answer, or moving to another request, sets
            // `presented` directly.
            .sheet(item: Binding(get: { presented }, set: { request in
                if request == nil, let closed = presented { deferredIDs.insert(closed.id) }
                presented = request
            })) { request in
                AgentInteractionSheet(request: request, drafts: Binding(
                    get: { drafts[request.id] ?? request.questions.map { AgentQuestionDraft(question: $0) } },
                    set: { drafts[request.id] = $0 }
                ), detent: $detent, respond: { decision in
                    try await respond(request, decision)
                    if presented?.id == request.id { presented = nil }
                })
                .id(request.id)
            }
            .alert(
                alerted?.title ?? "",
                isPresented: Binding(get: { alerted != nil }, set: { if !$0 { alerted = nil } }),
                presenting: alerted
            ) { request in
                if request.supportsResponse {
                    Button("Allow", role: .confirm) { submit(AgentDecision(allowed: true), to: request) }
                    Button("Decline", role: .destructive) { submit(AgentDecision(allowed: false), to: request) }
                    // Leaves it pending; Review Request in the toolbar brings it back.
                    Button("Not Now", role: .cancel) { deferredIDs.insert(request.id) }
                } else if let openTerminal {
                    Button("Open in Terminal", action: openTerminal)
                    Button("Not Now", role: .cancel) { deferredIDs.insert(request.id) }
                } else {
                    Button("OK", role: .cancel) {}
                }
            } message: { request in
                Text(Self.summary(of: request.detail))
            }
            .alert("Couldn’t Send Response", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) { error = nil }
            } message: {
                Text(error ?? "")
            }
    }

    private func presentIfNeeded() {
        if let first = requests.first, deferredIDs.contains(first.id) {
            present(nil)
        } else {
            present(requests.first)
        }
    }

    /// Opens a request the user set aside, or raises its lowered sheet.
    private func review(_ request: AgentInteraction) {
        guard presented?.id != request.id else {
            detent = AgentInteractionSheet.defaultDetent
            return
        }
        deferredIDs.remove(request.id)
        present(request)
    }

    private func present(_ request: AgentInteraction?) {
        guard let request else {
            presented = nil
            alerted = nil
            return
        }
        guard canPresent else { return }
        prepareToPresent()
        if request.questions.isEmpty {
            presented = nil
            alerted = request
        } else {
            alerted = nil
            if presented?.id != request.id { detent = AgentInteractionSheet.defaultDetent }
            presented = request
        }
    }

    private func submit(_ decision: AgentDecision, to request: AgentInteraction) {
        Task {
            do { try await respond(request, decision) }
            catch { self.error = error.localizedDescription }
        }
    }

    /// Enough of the request to recognize it, never a whole diff: what a tool's
    /// input says it does (Claude sends the input as JSON), else its first line.
    private static func summary(of detail: String) -> String {
        var line = detail.split(whereSeparator: \.isNewline).first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map(String.init) ?? ""
        if let input = (try? JSONSerialization.jsonObject(with: Data(detail.utf8))) as? [String: Any],
           let described = ["description", "command", "file_path", "path", "url", "prompt"].lazy.compactMap({ input[$0] as? String }).first {
            line = described
        }
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > 160 ? trimmed.prefix(160) + "…" : trimmed
    }
}

/// Opens the conversation's pending request, or raises its lowered sheet.
struct AgentRequestReview {
    let kind: AgentInteraction.Kind
    let isEnabled: Bool
    let open: () -> Void
}

extension EnvironmentValues {
    @Entry var agentRequestReview: AgentRequestReview?
}
