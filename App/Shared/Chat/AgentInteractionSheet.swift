import SwiftUI
#if os(iOS)
import UIKit
#endif

/// One native decision form for the host and companion.
struct AgentInteractionSheet: View {
    let request: AgentInteraction
    let respond: (AgentDecision) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var drafts: [AgentQuestionDraft]
    @State private var isResponding = false
    @State private var error: String?
    #if os(iOS)
    @FocusState private var focusedQuestion: String?
    @State private var isKeyboardVisible = false
    @State private var pendingDecision: AgentDecision?
    #endif

    init(request: AgentInteraction, respond: @escaping (AgentDecision) async throws -> Void) {
        self.request = request
        self.respond = respond
        _drafts = State(initialValue: request.questions.map { AgentQuestionDraft(question: $0) })
    }

    var body: some View {
        NavigationStack {
            Form {
                if request.questions.isEmpty {
                    Section {
                        Text(verbatim: request.title).textSelection(.enabled)
                        if !request.detail.isEmpty {
                            Text(verbatim: request.detail).textSelection(.enabled)
                        }
                    }
                    if request.supportsResponse {
                        Section {
                            ForEach(request.options, id: \.decision) { option in
                                VStack(alignment: .leading) {
                                    Button {
                                        submit(.approval(decision: option.decision))
                                    } label: {
                                        Text(verbatim: option.label)
                                    }
                                    if let warning = option.warning {
                                        Text(verbatim: warning).foregroundStyle(.orange)
                                    }
                                }
                            }
                        }
                    }
                }
                if !request.supportsResponse {
                    Text("Continue in T3 Code to handle this request.")
                }
                ForEach($drafts) { $draft in
                    Section {
                        if draft.question.multiSelect {
                            ForEach(draft.question.options) { option in
                                Toggle(isOn: Binding(
                                    get: { draft.selections.contains(option.id) },
                                    set: { selected in
                                        if selected {
                                            draft.text = ""
                                            draft.selections.append(option.id)
                                        } else {
                                            draft.selections.removeAll { $0 == option.id }
                                        }
                                    }
                                )) {
                                    optionLabel(option)
                                }
                            }
                        } else if !draft.question.options.isEmpty {
                            Picker(selection: Binding(
                                get: { draft.selections.first },
                                set: { value in
                                    draft.selections = value.map { [$0] } ?? []
                                    if value != nil { draft.text = "" }
                                }
                            )) {
                                if draft.question.required == false {
                                    Text("Skip").tag(nil as String?)
                                } else if draft.selections.isEmpty {
                                    Text(draft.text.isEmpty ? "Choose an answer" : "Another answer")
                                        .tag(nil as String?)
                                        .disabled(true)
                                }
                                ForEach(draft.question.options) { option in
                                    LabeledContent {} label: { optionLabel(option) }
                                        .tag(Optional(option.id))
                                }
                            } label: { EmptyView() }
                            .accessibilityLabel("Answer")
                            #if os(macOS)
                            .pickerStyle(.radioGroup)
                            #else
                            .pickerStyle(.inline)
                            #endif
                        }
                        if draft.question.allowCustomAnswer != false {
                            TextField(
                                draft.question.options.isEmpty ? "Your answer" : "Another answer",
                                text: $draft.text,
                                prompt: Text(draft.question.options.isEmpty ? "Your answer" : "Another answer"),
                                axis: .vertical
                            )
                                #if os(iOS)
                                .focused($focusedQuestion, equals: draft.id)
                                #endif
                                #if os(macOS)
                                .labelsHidden()
                                .frame(maxWidth: .infinity, alignment: .leading)
                                #endif
                                .onChange(of: draft.text) {
                                    if !draft.text.isEmpty { draft.selections.removeAll() }
                                }
                        }
                    } header: {
                        Text(draft.question.question)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(request.questions.isEmpty ? "Review Request" : "Question")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                if request.supportsResponse {
                    ToolbarItem(placement: .cancellationAction) {
                        if request.dismissible == true {
                            Button("Dismiss", role: .destructive) { submit(.dismiss) }
                        } else {
                            Button("Not Now") { dismiss() }
                        }
                    }
                    if !drafts.isEmpty {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Submit", systemImage: "arrow.up", role: .confirm) {
                                submit(.answers(values: Dictionary(uniqueKeysWithValues: drafts.map { ($0.id, $0.answers) })))
                            }
                        }
                    }
                }
                if !request.supportsResponse {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
                if isResponding {
                    ToolbarItem { ProgressView().controlSize(.small) }
                }
            }
            .disabled(isResponding)
        }
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 520, minHeight: 300, idealHeight: 440)
        #else
        .presentationDetents([.medium, .large])
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            isKeyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            isKeyboardVisible = false
            if let decision = pendingDecision {
                pendingDecision = nil
                sendResponse(decision)
            }
        }
        #endif
        .interactiveDismissDisabled(request.supportsResponse || isResponding)
        .alert("Couldn’t Send Response", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
    }

    @ViewBuilder
    private func optionLabel(_ option: AgentQuestionOption) -> some View {
        Text(option.label)
        if !option.description.isEmpty, option.description != option.label {
            Text(option.description)
        }
    }

    private func submit(_ decision: AgentDecision) {
        guard !isResponding else { return }
        isResponding = true
        #if os(iOS)
        focusedQuestion = nil
        if isKeyboardVisible {
            // Responding can also remove the request and dismiss this sheet
            // from its parent, so wait before sending the answer at all.
            pendingDecision = decision
            return
        }
        #endif
        sendResponse(decision)
    }

    private func sendResponse(_ decision: AgentDecision) {
        Task {
            defer { isResponding = false }
            do { try await respond(decision); dismiss() }
            catch { self.error = error.localizedDescription }
        }
    }
}

nonisolated extension AgentQuestionOption: Identifiable {
    var id: String { value ?? label }
}
