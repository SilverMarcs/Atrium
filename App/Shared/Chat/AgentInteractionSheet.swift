import SwiftUI
#if os(iOS)
import UIKit
#endif

/// One native decision form for the Mac and iOS apps.
struct AgentInteractionSheet: View {
    let request: AgentInteraction
    let respond: (AgentDecision) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var drafts: [AgentQuestionDraft]
    @State private var isResponding = false
    @State private var error: String?
    @State private var dictation = FieldDictation()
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
                if request.questions.isEmpty, !request.detail.isEmpty {
                    Section { Text(request.detail).textSelection(.enabled) }
                }
                ForEach($drafts) { $draft in
                    Section {
                        if draft.question.allowsMultiple {
                            ForEach(draft.question.options, id: \.self) { option in
                                Toggle(isOn: Binding(
                                    get: { draft.selections.contains(option) },
                                    set: { selected in
                                        if selected { draft.selections.insert(option) }
                                        else { draft.selections.remove(option) }
                                    }
                                )) {
                                    Text(option)
                                    if let description = draft.question.optionDescriptions[option]?.trimmingCharacters(in: .whitespacesAndNewlines),
                                       !description.isEmpty, description != option.trimmingCharacters(in: .whitespacesAndNewlines) {
                                        Text(description)
                                    }
                                }
                            }
                        } else if !draft.question.options.isEmpty {
                            Picker(selection: Binding(
                                get: { draft.selections.first ?? "" },
                                set: { value in
                                    draft.selections = value.isEmpty ? [] : [value]
                                    if !value.isEmpty { draft.text = "" }
                                }
                            )) {
                                ForEach(draft.question.options, id: \.self) { option in
                                    LabeledContent {} label: {
                                        Text(option)
                                        if let description = draft.question.optionDescriptions[option]?.trimmingCharacters(in: .whitespacesAndNewlines),
                                       !description.isEmpty, description != option.trimmingCharacters(in: .whitespacesAndNewlines) {
                                            Text(description)
                                        }
                                    }
                                    .tag(option)
                                }
                            }
                            label: { EmptyView() }
                            .accessibilityLabel("Answer")
                            #if os(macOS)
                            .pickerStyle(.radioGroup)
                            #else
                            .pickerStyle(.inline)
                            #endif
                        }
                        if draft.question.isSecret {
                            SecureField("Your answer", text: $draft.text, prompt: Text("Your answer"))
                                #if os(iOS)
                                .focused($focusedQuestion, equals: draft.id)
                                #endif
                                #if os(macOS)
                                .labelsHidden()
                                .frame(maxWidth: .infinity, alignment: .leading)
                                #endif
                        } else {
                            HStack(alignment: .top) {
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
                                        if !draft.question.allowsMultiple, !draft.text.isEmpty { draft.selections.removeAll() }
                                    }
                                FieldDictationButton(dictation: dictation, field: draft.id, text: $draft.text)
                            }
                        }
                    } header: {
                        Text(draft.question.title)
                    } footer: {
                        if let note = draft.question.note, !note.isEmpty {
                            QuestionNote(markdown: note)
                        }
                    }
                }

            }
            .formStyle(.grouped)
            .navigationTitle(request.kind == .secret ? "Secret" : "Question")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                if request.supportsResponse {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Decline", role: .destructive) { submit(AgentDecision(allowed: false)) }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        #if os(iOS)
                        if isResponding {
                            ProgressView()
                                .controlSize(.small)
                                .accessibilityLabel("Sending response")
                        } else {
                            Button(drafts.isEmpty ? "Allow" : "Submit", systemImage: drafts.isEmpty ? "checkmark" : "arrow.up", role: .confirm) {
                                submit(AgentDecision(allowed: true, answers: Dictionary(uniqueKeysWithValues: drafts.map { ($0.id, $0.answers) })))
                            }
                            .labelStyle(.iconOnly)
                            .disabled(dictation.isActive || !drafts.allSatisfy { !$0.answers.isEmpty })
                        }
                        #else
                        Button(drafts.isEmpty ? "Allow" : "Submit", role: .confirm) {
                            submit(AgentDecision(allowed: true, answers: Dictionary(uniqueKeysWithValues: drafts.map { ($0.id, $0.answers) })))
                        }
                        .disabled(dictation.isActive || !drafts.allSatisfy { !$0.answers.isEmpty })
                        #endif
                    }
                }
                if !request.supportsResponse {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
                #if os(macOS)
                if isResponding {
                    ToolbarItem { ProgressView().controlSize(.small) }
                }
                #endif
            }
            .disabled(isResponding)
        }
        .fieldDictation(dictation)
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

/// What a question is for, with any links in it, under the question.
private struct QuestionNote: View {
    let markdown: String

    var body: some View {
        Text((try? AttributedString(markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(markdown))
    }
}
