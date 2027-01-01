import SwiftDictationUI
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// One native decision form for the Mac and iOS apps. Later, or closing it
/// any other way, leaves the request pending with its answer so far.
struct AgentInteractionSheet: View {
    /// On iPhone the sheet lowers to a strip, so the chat behind it can be read and scrolled.
    static let loweredDetent = PresentationDetent.fraction(0.3)
    static let defaultDetent = PresentationDetent.medium

    let request: AgentInteraction
    @Binding var drafts: [AgentQuestionDraft]
    @Binding var detent: PresentationDetent
    let respond: (AgentDecision) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var isResponding = false
    @State private var error: String?
    @State private var dictation = FieldDictation()
    #if os(iOS)
    @FocusState private var focusedQuestion: String?
    @State private var isKeyboardVisible = false
    @State private var pendingDecision: AgentDecision?
    #endif

    private var answers: AgentDecision {
        AgentDecision(allowed: true, answers: Dictionary(uniqueKeysWithValues: drafts.map { ($0.id, $0.answers) }))
    }

    private var isAnswered: Bool { drafts.allSatisfy { !$0.answers.isEmpty } }

    var body: some View {
        Group {
            #if os(macOS)
            // The question heads the form, so no title bar above it.
            VStack(spacing: 0) {
                form
                macActions
            }
            #else
            NavigationStack { form }
            #endif
        }
        .fieldDictation(dictation)
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 520, minHeight: 300, idealHeight: 440)
        #else
        .presentationDetents([Self.loweredDetent, .medium, .large], selection: $detent)
        .presentationBackgroundInteraction(.enabled(upThrough: Self.loweredDetent))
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
        .interactiveDismissDisabled(isResponding)
        .alert("Couldn’t Send Response", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
    }

    private var form: some View {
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
        #if os(iOS)
        // No title, to leave the bar to its actions.
        .toolbarTitleDisplayMode(.inline)
        .toolbar { phoneActions }
        #endif
        .disabled(isResponding)
    }

    #if os(iOS)
    @ToolbarContentBuilder private var phoneActions: some ToolbarContent {
        if request.supportsResponse {
            ToolbarItem(placement: .topBarLeading) {
                Button("Later") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            ToolbarSpacer(.fixed, placement: .topBarLeading)
            ToolbarItem(placement: .topBarLeading) {
                Button("Decline", role: .destructive) { submit(AgentDecision(allowed: false)) }
            }
            ToolbarItem(placement: .confirmationAction) {
                if isResponding {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Sending response")
                } else {
                    Button(drafts.isEmpty ? "Allow" : "Submit", systemImage: drafts.isEmpty ? "checkmark" : "arrow.up", role: .confirm) {
                        submit(answers)
                    }
                    .labelStyle(.iconOnly)
                    .disabled(!isAnswered || dictation.isActive)
                }
            }
        } else {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
    }
    #endif

    #if os(macOS)
    /// Decline stands apart from the way out and the answer. Esc sets the request aside.
    private var macActions: some View {
        HStack {
            if request.supportsResponse {
                Button("Decline", role: .destructive) { submit(AgentDecision(allowed: false)) }
                    .foregroundStyle(.red)
                Spacer()
                if isResponding {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Sending response")
                }
                Button("Later") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(drafts.isEmpty ? "Allow" : "Submit") { submit(answers) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isAnswered || dictation.isActive)
            } else {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .disabled(isResponding)
        .padding([.horizontal, .bottom], 20)
        .padding(.top, 12)
    }
    #endif

    private func submit(_ decision: AgentDecision) {
        guard !isResponding else { return }
        isResponding = true
        #if os(iOS)
        // Another keyboard, such as the composer's behind a lowered sheet, isn't this sheet's to wait for.
        let ownsKeyboard = focusedQuestion != nil
        focusedQuestion = nil
        if ownsKeyboard, isKeyboardVisible {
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
            // The parent closes the sheet once the answer is sent.
            do { try await respond(decision) }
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
