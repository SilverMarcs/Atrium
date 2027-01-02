import PhotosUI
import SwiftDictation
import SwiftUI

/// A task's prompt draft with its attached images, its dictation, and any
/// message being edited. The Mac and iOS composers both present one.
@MainActor
@Observable
final class TaskComposer {
    let dictation = Dictation()
    private var ordinaryDraft = ""
    private(set) var messageEdit: ConversationMessageEdit?
    private(set) var editedPromptID: UUID?
    /// Editing uses a separate draft, leaving the ordinary composer untouched.
    var draft: String {
        get { messageEdit?.text ?? ordinaryDraft }
        set {
            if let messageEdit { messageEdit.text = newValue }
            else { ordinaryDraft = newValue }
        }
    }

    /// The editor's selection in the draft, as it reports it.
    var selection: NSRange?

    /// The slash name being typed at the caret, while the user is choosing a skill.
    var skillQuery: ComposerSkillQuery? {
        ComposerSkillQuery(draft: draft, selection: selection)
    }

    /// Every skill for a bare /, else those whose names contain what's typed.
    func matchingSkills(in skills: [AgentSkill]) -> [AgentSkill] {
        guard let name = skillQuery?.name else { return [] }
        return skills.filter { name.isEmpty || $0.name.localizedStandardContains(name) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Replaces the slash name being typed with `skill`'s, the caret after it.
    func selectSkill(_ skill: AgentSkill) {
        guard let query = skillQuery else { return }
        let replacement = "/\(skill.name) "
        draft = textEditor?.replace(query.range, with: replacement, in: draft)
            ?? (draft as NSString).replacingCharacters(in: query.range, with: replacement)
    }

    /// A sent prompt waits for the recording to be transcribed. The draft
    /// is free for the next prompt meanwhile, but dictation isn't.
    private(set) var isSubmittingDictation = false
    /// The transcript of the recording a sent prompt waits for, which goes
    /// to it rather than the draft.
    @ObservationIgnored private var sentTranscript: String?
    /// Sent prompts this composer still prepares, such as uploading their
    /// files. It stays until they're sent, to take back any that fail.
    @ObservationIgnored private var preparations = 0
    /// The newest prompt being queued, which any queued after it wait for.
    @ObservationIgnored private var queueing: Task<Void, Never>?
    var isPreparing: Bool { preparations > 0 }
    private(set) var feedback: ComposerFeedback?
    /// Changes when a transcript lands in the draft, so the field can take focus.
    private(set) var focusRequestID: UUID?
    private var ordinaryImages: [ComposerImage] = []
    var images: [ComposerImage] {
        get { messageEdit?.addedImages ?? ordinaryImages }
        set {
            if let messageEdit { messageEdit.addedImages = newValue }
            else { ordinaryImages = newValue }
        }
    }

    private var ordinaryTextAttachments: [ComposerTextAttachment] = []
    /// Quotes and large pastes stay with the ordinary draft during a message edit.
    var textAttachments: [ComposerTextAttachment] { messageEdit == nil ? ordinaryTextAttachments : [] }
    /// The quote or paste being edited in its sheet.
    var presentedTextAttachment: ComposerTextAttachment?

    private var ordinaryFiles: [ComposerFile] = []
    /// Files can't be added to a sent message, so they stay with the ordinary draft.
    var files: [ComposerFile] { messageEdit == nil ? ordinaryFiles : [] }

    /// Whether text, images or files sit above the composer.
    var hasAttachments: Bool { !textAttachments.isEmpty || !images.isEmpty || !files.isEmpty }

    /// Starts a quote of `text`, to reply to in its sheet.
    func quote(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, messageEdit == nil else { return }
        presentedTextAttachment = .quote(text)
    }

    /// Keep large pastes out of the editor's per-keystroke layout. Replacing
    /// selected text and editing a sent message still use native paste.
    func attachLargePaste(_ text: String) -> Bool {
        let threshold = 4_000
        guard messageEdit == nil, (selection?.length ?? 0) == 0,
              !text.dropFirst(threshold - 1).isEmpty,
              text.contains(where: { !$0.isWhitespace }) else { return false }
        ordinaryTextAttachments.append(ComposerTextAttachment(kind: .paste, text: text))
        return true
    }

    /// Adds a new quote or updates an existing card in place.
    func save(_ attachment: ComposerTextAttachment) {
        if let index = ordinaryTextAttachments.firstIndex(where: { $0.id == attachment.id }) {
            ordinaryTextAttachments[index] = attachment
        } else {
            ordinaryTextAttachments.append(attachment)
        }
    }

    func remove(_ attachment: ComposerTextAttachment) {
        ordinaryTextAttachments.removeAll { $0.id == attachment.id }
    }

    /// Why an image or item couldn't be attached, until it's been shown.
    var attachmentError: String?

    @ObservationIgnored lazy var pasteDelegate = ComposerPasteDelegate(composer: self)
    @ObservationIgnored weak var textEditor: (any ComposerTextInserting)?
    var isPickingPhotos = false
    var isImportingFiles = false
    /// The project's scratchpad sheet, opened from the attachment menu.
    var isShowingScratchpad = false
    /// Answers to the task's pending questions, kept while one is set aside.
    var questionDrafts: [AgentInteraction.ID: [AgentQuestionDraft]] = [:]
    /// Mirrors the composer's focus, where the timeline observes it to scroll
    /// to the latest message (`FocusState` is view-local).
    var isFocused = false

    #if os(iOS)
    var isTakingPhoto = false

    /// As in Relay, context-menu dismissal must finish before it restores keyboard focus.
    static let contextMenuDismissalDelay: Duration = .milliseconds(200)
    #else
    /// A Mac menu has closed by the time its action runs.
    static let contextMenuDismissalDelay: Duration = .zero
    #endif

    /// Protect an unsent recording, and avoid reopening the same message
    /// over its own draft.
    func canBeginEditing(_ messageID: String) -> Bool {
        !dictation.hasSession && messageEdit?.messageID != messageID
    }

    func beginEditing(_ message: TranscriptMessage, in item: HostTask) {
        guard canBeginEditing(message.id),
              let edit = ConversationMessageEdit(message: message, item: item) else { return }
        dictation.cancel()
        messageEdit = edit
    }

    func cancelEdit() {
        dictation.cancel()
        messageEdit = nil
    }

    /// Starts recording, or stops and inserts its transcript at the editor's selection.
    func toggleDictation(using settings: DictationSettings) {
        guard !isSubmittingDictation, let service = settings.service else { return }
        dictation.toggle(using: service) { [weak self] in
            // Send while recording is one action, with immediate feedback. Its
            // transcription must not produce more taps.
            guard let self, !isSubmittingDictation else { return }
            provideFeedback(.recordingStarted)
        } deliver: { [weak self] text in
            guard let self else { return }
            if isSubmittingDictation { return sentTranscript = text }
            draft = textEditor?.insertDictation(text, in: draft)
                ?? DictationInsertion.insert(text, into: draft)
            focusRequestID = UUID()
            provideFeedback(.transcriptReady)
        }
    }

    private func provideFeedback(_ kind: ComposerFeedback.Kind) {
        feedback = ComposerFeedback(kind: kind)
    }

    var remainingImageSlots: Int { max(HostProtocol.maxPromptImages - images.count - (messageEdit?.images.count ?? 0), 0) }

    /// Whether there's a prompt or an attachment to send.
    var hasContent: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || hasAttachments
            || messageEdit?.images.isEmpty == false || messageEdit?.filePaths.isEmpty == false
    }

    /// Send, or Stop while the agent works and there's nothing new to send.
    /// Sending never waits here: the prompt shows in the timeline at once,
    /// with any work it needs first.
    func sendState(for item: HostTask?) -> ComposerSendState {
        guard let item, !isRecording else { return .send }
        let actions = item.task.actions
        if actions.contains(.interrupt) {
            return actions.contains(.prompt) && hasContent ? .send : .stop
        }
        return .send
    }

    /// Dictating into the draft, rather than for a prompt already sent.
    private var isRecording: Bool { dictation.isActive && !isSubmittingDictation }

    /// Whether there's something to send, or a recording to transcribe and
    /// send. An agent that can't take a prompt says why when it's sent.
    var canSend: Bool {
        messageEdit?.canSubmit != false && (hasContent || isRecording)
    }

    /// Throws when the draft already has as many images as it can take.
    func checkImageSlot() throws {
        guard remainingImageSlots > 0 else { throw ComposerPasteError.imageLimit(HostProtocol.maxPromptImages) }
    }

    /// Attaches images picked from the photo library.
    func attach(_ items: [PhotosPickerItem]) async {
        await attachImages(items) { item in
            guard let data = try await item.loadTransferable(type: Data.self) else { return nil }
            return await ComposerImage.prepare(data)
        }
    }

    /// Attaches photos taken with the camera.
    func attach(_ sources: [Data]) async {
        await attachImages(sources) { await ComposerImage.prepare($0) }
    }

    /// Attaches picked files: images as images, and any other file as it is.
    /// Stops at the first that can't be attached, saying why.
    func attach(contentsOf urls: [URL]) async {
        do {
            for url in urls {
                try receive(await ComposerPasteContent.loadAttachment(contentsOf: url))
            }
        } catch {
            attachmentError = error.localizedDescription
        }
    }

    /// Attaches a file, within what one prompt can carry.
    func attach(_ file: ComposerFile) throws {
        guard messageEdit == nil else { throw ComposerPasteError.fileDuringEdit }
        guard ordinaryFiles.count < HostProtocol.maxPromptFiles else {
            throw ComposerPasteError.fileCountLimit(HostProtocol.maxPromptFiles)
        }
        guard ordinaryFiles.reduce(file.byteCount, { $0 + $1.byteCount }) <= HostProtocol.maxPromptFileBytes else {
            throw ComposerPasteError.fileLimit
        }
        ordinaryFiles.append(file)
    }

    func remove(_ file: ComposerFile) {
        ordinaryFiles.removeAll { $0.id == file.id }
    }

    func attachPastedImage(_ image: ComposerImage) throws {
        try checkImageSlot()
        images.append(image)
    }

    /// Attaches images up to `HostProtocol.maxPromptImages`, stopping at the first that can't be
    /// and saying why.
    private func attachImages<Source>(_ sources: [Source], load: (Source) async throws -> ComposerImage?) async {
        do {
            for source in sources {
                try checkImageSlot()
                guard let image = try await load(source) else { throw ComposerPasteError.unreadableImage }
                try attachPastedImage(image)
            }
        } catch {
            attachmentError = error.localizedDescription
        }
    }

    /// Adds dropped text to the draft, or a dropped image or file to its attachments.
    func receive(_ content: ComposerPasteContent) throws {
        switch content {
        case .text(let text):
            if !attachLargePaste(text) { draft += text }
        case .image(let image):
            try attachPastedImage(image)
        case .file(let file):
            try attach(file)
        }
    }

    func remove(_ image: ComposerImage) {
        images.removeAll { $0.id == image.id }
    }

    /// Sends the draft and its images to the task's agent, or explains why it
    /// can't take a prompt right now. The draft is kept when nothing is sent.
    /// The prompt shows in the timeline at once, and the composer is free
    /// for the next. Work it needs first, such as finishing dictation or
    /// uploading files, happens there; one that fails comes back here.
    /// A recording already waiting for Retry stays with the composer when
    /// the rest of the draft is sent.
    /// - Parameters:
    ///   - animator: Flies the sent prompt's bubble in from the composer.
    /// - Returns: Whether the prompt was sent.
    @discardableResult
    func submit(
        to item: HostTask,
        animator: PromptFlights,
        mode: SendMode = .steer
    ) -> Bool {
        if let edit = messageEdit { return submit(edit, to: item, animator: animator) }
        let transcribes = isRecording
        guard hasContent || transcribes else { return false }
        let task = item.task
        guard task.actions.contains(.prompt) else {
            let provider = item.host.info(of: task.provider).name
            item.host.actionError = task.status == .waiting
                ? "\(provider) is waiting for an answer. Reply on your host."
                : "\(provider) can’t take a prompt right now."
            return false
        }
        let outgoing = takeDraft()
        let preparation: PendingPrompt.Preparation? = transcribes ? .transcribing : outgoing.needsUpload ? .uploading : nil
        if mode == .queue, task.status.isWorking {
            provideFeedback(.send)
            queue(outgoing, preparing: preparation, to: item)
            return true
        }
        let id = send(outgoing.displayText, images: outgoing.imageData, to: item, animator: animator, preparing: preparation)
        guard preparation != nil else { return true }
        let host = item.host
        let taskID = task.id
        let session = transcribes ? takeDictation() : nil
        preparations += 1
        Task { [outgoing] in
            defer { preparations -= 1 }
            var outgoing = outgoing
            do {
                try await prepare(&outgoing, recording: session, on: host) { text in
                    host.conversations.update(id, in: host.resolvedTaskID(taskID)) {
                        $0.text = text
                        $0.state = .preparing(.uploading)
                    }
                    animator.reveal(text, of: id)
                }
                host.finishPreparing(id, text: outgoing.prompt, images: outgoing.imageData, in: taskID)
                animator.reveal(outgoing.prompt, of: id)
            } catch {
                animator.release(id)
                host.cancelPreparing(id, in: taskID)
                putBack(outgoing)
                if !(error is CancellationError) { host.actionError = error.localizedDescription }
            }
        }
        return true
    }

    /// Sends an edited message in place of the original and what followed,
    /// which leave the timeline at once. An edit the host can't make comes
    /// back to the composer, saying why.
    private func submit(_ edit: ConversationMessageEdit, to item: HostTask, animator: PromptFlights) -> Bool {
        let transcribes = isRecording
        guard transcribes ? edit.canReplace : edit.canSubmit else { return false }
        let added = edit.addedImages.map(\.data)
        let selection = selection
        let session = transcribes ? takeDictation() : nil
        messageEdit = nil
        let id = send(edit.replacementText, images: edit.images + added, to: item, animator: animator,
                      preparing: transcribes ? .transcribing : .rewinding, replacing: edit.messageID)
        editedPromptID = id
        let host = item.host
        preparations += 1
        Task {
            defer { preparations -= 1 }
            do {
                // Dictation into the edit goes where the caret was.
                if let session {
                    let transcript = try await transcribe(session)
                    edit.text = DictationInsertion(transcript: transcript, draft: edit.text, selection: selection)
                        .applying(to: edit.text)
                    host.conversations.update(id, in: edit.taskID) {
                        $0.text = edit.replacementText
                        $0.state = .preparing(.rewinding)
                    }
                    animator.reveal(edit.replacementText, of: id)
                }
                let text = edit.replacementText
                let originals = try await edit.rewind()
                host.finishPreparing(id, text: text, images: originals + added, in: edit.taskID)
            } catch {
                animator.release(id)
                host.cancelPreparing(id, in: edit.taskID)
                if messageEdit == nil {
                    messageEdit = edit
                } else {
                    // Another message is being edited by now.
                    takeBack(edit.replacementText, images: added)
                    if !(error is CancellationError) { host.actionError = error.localizedDescription }
                }
            }
        }
        return true
    }

    /// Has the recording's transcript go to the prompt being sent, rather
    /// than the draft, from now on.
    /// - Returns: The recording's session, for `transcribe`.
    private func takeDictation() -> UUID {
        isSubmittingDictation = true
        sentTranscript = nil
        return dictation.sessionID
    }

    /// Waits for the recording a sent prompt took to be transcribed. A
    /// failed one stays with the composer to try again.
    private func transcribe(_ session: UUID) async throws -> String {
        defer {
            sentTranscript = nil
            isSubmittingDictation = false
        }
        guard await dictation.finish(session: session), let sentTranscript else { throw CancellationError() }
        return sentTranscript
    }

    /// Gets a sent prompt ready for the host: its recording becomes text,
    /// then its files are uploaded.
    /// - Parameter showUploading: Shows its text while its files go.
    private func prepare(
        _ outgoing: inout OutgoingPrompt, recording session: UUID?, on host: HostClient, showUploading: (String) -> Void
    ) async throws {
        if let session { outgoing.insert(try await transcribe(session)) }
        guard outgoing.needsUpload else { return }
        showUploading(outgoing.displayText)
        try await outgoing.upload(to: host)
    }

    /// Has the prompt wait for the agent's turn to end. It shows waiting at
    /// once, while any dictation or files it carries are made ready. One the
    /// host turns down comes back to the composer.
    private func queue(_ outgoing: OutgoingPrompt, preparing preparation: PendingPrompt.Preparation?, to item: HostTask) {
        let host = item.host
        let taskID = item.task.id
        let id = host.showQueueing(outgoing.displayText, images: outgoing.imageData, to: taskID, preparing: preparation ?? .waiting)
        let session = preparation == .transcribing ? takeDictation() : nil
        // The host adds prompts queued one after another in the order sent.
        let earlier = queueing
        preparations += 1
        queueing = Task { [outgoing] in
            defer { preparations -= 1 }
            var outgoing = outgoing
            do {
                try await prepare(&outgoing, recording: session, on: host) { text in
                    host.conversations.updateQueueing(id, in: taskID) {
                        $0.text = text
                        $0.state = .preparing(.uploading)
                    }
                }
                await earlier?.value
                try await host.queuePrompt(id, text: outgoing.prompt, images: outgoing.imageData, to: taskID)
            } catch {
                putBack(outgoing)
                if !(error is CancellationError) { host.actionError = error.localizedDescription }
            }
            host.conversations.stopQueueing(id, in: taskID)
            // Any queued after this one wait for those before it too.
            await earlier?.value
        }
    }

    /// Takes the task's queued prompt back into the composer to edit, ahead
    /// of anything already drafted. Sending it again queues it again.
    func editQueuedPrompt(of item: HostTask) {
        Task {
            do { restore(try await item.host.takeQueuedPrompt(from: item.task.id)) }
            catch { item.host.actionError = error.localizedDescription }
        }
    }

    /// Sends the waiting prompt through the ordinary steering path, in the
    /// row it waited in. One the host doesn't take stays queued.
    func sendQueuedPromptNow(of item: HostTask) {
        let host = item.host
        let taskID = item.task.id
        // Only once the host has all of it, and only once.
        guard host.conversations.queueing[taskID] == nil, let queued = host.task(taskID)?.queuedPrompt,
              host.conversations.pendingPrompts[taskID]?.contains(where: { $0.id == queued.id }) != true else { return }
        let id = host.sendPrompt(queued.text, images: queued.images, to: taskID, id: queued.id, preparing: .takingFromQueue)
        Task {
            do {
                let prompt = try await host.takeQueuedPrompt(from: taskID)
                host.finishPreparing(id, text: prompt.text, images: prompt.images, in: taskID)
            } catch {
                host.cancelPreparing(id, in: taskID)
                host.followQueuedPrompt(in: taskID)
                host.actionError = error.localizedDescription
            }
        }
    }

    /// Whether there's a draft to put aside in the scratchpad.
    var hasScratchpadContent: Bool { messageEdit == nil && hasContent }

    /// Moves the draft, its text attachments and its images into the project's
    /// scratchpad. One the host turns down comes back to the composer. Files
    /// would outlive their week on the host there, so a draft with files stays.
    func addToScratchpad(of item: HostTask) {
        guard hasScratchpadContent, let workspaceID = item.task.workspaceID else { return }
        guard files.isEmpty else {
            item.host.actionError = "The scratchpad keeps text and images only. Send or remove the attached files first."
            return
        }
        let outgoing = takeDraft()
        provideFeedback(.scratchpad)
        Task {
            do {
                _ = try await item.host.request(
                    .workspace(id: workspaceID, action: .addToScratchpad(text: outgoing.prompt, images: outgoing.imageData)))
            } catch {
                putBack(outgoing)
                item.host.actionError = error.localizedDescription
            }
        }
    }

    /// Takes the ordinary draft and what's attached to it out of the
    /// composer, which is free for the next.
    private func takeDraft() -> OutgoingPrompt {
        defer { (ordinaryDraft, ordinaryImages, ordinaryFiles, ordinaryTextAttachments) = ("", [], [], []) }
        return OutgoingPrompt(
            draft: ordinaryDraft, selection: selection, images: ordinaryImages,
            files: ordinaryFiles, attachments: ordinaryTextAttachments)
    }

    /// Puts a draft the host didn't take back in the ordinary draft, ahead of
    /// anything drafted since, with its cards and files as they were. A
    /// message edit on screen stays as it is.
    private func putBack(_ outgoing: OutgoingPrompt) {
        ordinaryDraft = QueuedPrompt.joined(ordinaryDraft, to: outgoing.draft)
        ordinaryImages = outgoing.images + ordinaryImages
        ordinaryFiles = outgoing.files + ordinaryFiles
        ordinaryTextAttachments = outgoing.attachments + ordinaryTextAttachments
    }

    /// Puts text, such as a reply's selection or a draft written in the
    /// scratchpad, aside as a new draft, leaving the composer as it is. Text
    /// the host turns down comes to the composer instead, if it's empty.
    func addTextToScratchpad(_ text: String, of item: HostTask) {
        guard let workspaceID = item.task.workspaceID else { return }
        provideFeedback(.scratchpad)
        Task {
            do {
                _ = try await item.host.request(.workspace(id: workspaceID, action: .addToScratchpad(text: text, images: [])))
            } catch {
                if !hasContent { draft = text }
                item.host.actionError = error.localizedDescription
            }
        }
    }

    /// ⌘S: puts the draft aside, or on an empty composer brings back the
    /// newest draft in the scratchpad.
    func addToScratchpadOrRestoreNewest(of item: HostTask) {
        if hasScratchpadContent {
            addToScratchpad(of: item)
        } else if messageEdit == nil, let newest = item.scratchpad.first {
            restore(newest, from: item)
        }
    }

    /// Takes a draft out of the project's scratchpad into the composer, ahead
    /// of anything already drafted.
    func restore(_ draft: ScratchpadDraft, from item: HostTask) {
        guard let workspaceID = item.task.workspaceID else { return }
        Task {
            do { restore(try await item.host.takeScratchpadDraft(draft.id, from: workspaceID)) }
            catch { item.host.actionError = error.localizedDescription }
        }
    }

    /// Stops the agent's turn. The prompt queued behind it comes back to the
    /// composer rather than starting the next turn.
    func stop(_ item: HostTask) {
        provideFeedback(.stop)
        Task {
            do {
                if let queued = try await item.host.interrupt(item.task.id) { restore(queued) }
            } catch {
                item.host.actionError = error.localizedDescription
            }
        }
    }

    /// Puts a prompt taken back from the queue or the scratchpad in the
    /// ordinary draft, ahead of anything already there.
    func restore(_ prompt: (text: String, images: [Data])) {
        messageEdit = nil
        takeBack(prompt.text, images: prompt.images)
        focusRequestID = UUID()
    }

    /// Puts a prompt that couldn't be sent back in the ordinary draft, ahead
    /// of anything typed since, to send again. Its files are already on the host.
    func takeBack(_ text: String, images: [Data]) {
        let attached = PromptReference.files(in: text)
        ordinaryDraft = QueuedPrompt.joined(ordinaryDraft, to: attached.text)
        ordinaryImages = images.map { ComposerImage(data: $0) } + ordinaryImages
        ordinaryFiles = ComposerFile.saved(attached.paths) + ordinaryFiles
    }

    private func send(
        _ text: String, images: [Data], to item: HostTask, animator: PromptFlights,
        preparing: PendingPrompt.Preparation? = nil, replacing replacedMessageID: String? = nil
    ) -> UUID {
        provideFeedback(.send)
        // A delayed submission still goes to its original chat if the user left.
        let flight = animator.visibleTask == item.id ? animator : nil
        let promptID = UUID()
        // An edited prompt keeps its files, which show beside its bubble rather than in it.
        let (files, shownText) = PromptReference.files(in: text)
        flight?.willSend(promptID, text: shownText, images: images.count, files: files,
                         preparing: preparing, replacesMessage: replacedMessageID != nil)
        _ = item.host.sendPrompt(
            text, images: images, to: item.task.id, id: promptID, preparing: preparing, replacing: replacedMessageID)
        flight?.begin(promptID, text: shownText, images: images,
                      placeholder: preparing == .transcribing ? PromptBubble.dictationPlaceholder : nil)
        if preparing == .transcribing { flight?.hold(promptID, text: shownText) }
        return promptID
    }
}

/// A draft on its way, with what it carries, kept as it was so it can be
/// put back if it can't be sent.
struct OutgoingPrompt {
    private(set) var draft: String
    /// Where dictation still being transcribed goes in the draft.
    let selection: NSRange?
    let images: [ComposerImage]
    private(set) var files: [ComposerFile]
    let attachments: [ComposerTextAttachment]

    var imageData: [Data] { images.map(\.data) }
    /// Whether the host doesn't have all its files yet.
    var needsUpload: Bool { files.contains { $0.upload != nil } }

    /// The prompt as the agent gets it, once its files are on the host.
    var prompt: String {
        PromptReference.prompt(text, attaching: files.compactMap(\.savedPath))
    }

    /// The prompt as its bubble shows it meanwhile, naming each file even
    /// before the host has it.
    var displayText: String {
        PromptReference.prompt(text, attaching: files.map {
            $0.savedPath ?? "/\(PromptReference.filesFolder)/\($0.id.uuidString)/\($0.name)"
        })
    }

    private var text: String { ComposerTextAttachment.prompt(attachments: attachments, draft: draft) }

    /// Puts dictation's transcript where the caret was when it was sent.
    mutating func insert(_ transcript: String) {
        draft = DictationInsertion(transcript: transcript, draft: draft, selection: selection).applying(to: draft)
    }

    /// Has the host save the files it doesn't have yet. They stay as saved,
    /// so a prompt put back and sent again doesn't upload them again.
    mutating func upload(to host: HostClient) async throws {
        let pending = files.filter { $0.upload != nil }
        let paths = try await host.savePromptFiles(pending.compactMap(\.upload))
        let saved = Dictionary(uniqueKeysWithValues: zip(pending.map(\.id), paths))
        files = files.map { file in
            saved[file.id].map { ComposerFile(name: file.name, content: .saved(path: $0)) } ?? file
        }
    }
}
