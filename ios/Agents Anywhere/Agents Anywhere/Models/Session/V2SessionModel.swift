import Foundation
import Observation

/// Stable row identity: streamed changes only invalidate the affected row's observable value.
@MainActor @Observable
final class V2TimelineItemModel: Identifiable {
    let id: V2TimelineItemID
    private(set) var value: V2TimelineItem

    init(_ value: V2TimelineItem) { id = value.id; self.value = value }
    func update(_ value: V2TimelineItem) {
        // A streaming turn publishes the growing text several times per stored
        // sequence, so equal revision/updatedSeq does NOT mean equal content:
        // an identity-based shortcut here dropped two of every three frames.
        if self.value != value { self.value = value }
    }
}

@MainActor @Observable
final class V2SessionRuntimeModel {
    private(set) var state: V2RuntimeState?
    private(set) var capabilities: V2RuntimeCapabilitySnapshot?
    private(set) var notices: [V2RuntimeNotice] = []
    private(set) var isFresh = false

    func allows(_ id: V2CapabilityID) -> Bool {
        guard isFresh, let capability = capabilities?.capability(id: id) else { return false }
        return capability.supported && capability.available && capability.allowed
    }

    /// Returns whether the notice list changed, so forms are rebuilt only then.
    @discardableResult func update(_ data: V2SessionData?, connected: Bool) -> Bool {
        if state != data?.state { state = data?.state }
        if capabilities != data?.capabilities { capabilities = data?.capabilities }
        let notices = data?.notices ?? []
        let noticesChanged = self.notices != notices
        if noticesChanged { self.notices = notices }
        let fresh = connected && data?.liveStateIsFresh == true
        if isFresh != fresh { isFresh = fresh }
        return noticesChanged
    }
}

@MainActor @Observable
final class V2PendingMessage: Identifiable {
    enum Delivery: Hashable {
        case sending, accepted, confirmed
        case uncertain(V2ClientFailure)
        case rejected(V2ClientFailure)
    }
    let id: String
    let content: String
    private(set) var attachmentIDs: [V2AttachmentID]
    let localAttachmentIDs: [String]
    private(set) var attachments: [ChatAttachment]
    private(set) var delivery: Delivery = .sending
    var didRestoreDraft = false

    init(id: String, content: String, attachmentIDs: [V2AttachmentID], localAttachmentIDs: [String] = [], attachments: [ChatAttachment] = []) {
        self.id = id; self.content = content; self.attachmentIDs = attachmentIDs
        self.localAttachmentIDs = localAttachmentIDs
        self.attachments = attachments
    }

    func bindUpload(_ file: V2AttachmentReference, localID: String) {
        guard let index = attachments.firstIndex(where: { $0.id == localID }) else { return }
        attachments[index].uploaded = file
        attachmentIDs = attachments.compactMap { $0.uploaded?.fileId }
    }

    func update(_ delivery: Delivery) {
        // An authoritative echo can arrive before the HTTP request completes or fails.
        guard self.delivery != .confirmed else { return }
        self.delivery = delivery
    }
}

/// SwiftUI owns a reference obtained from repository.session(id:). Use connect() in
/// a view .task; cancellation releases that view's subscription. DTOs never own I/O.
@MainActor @Observable
final class V2SessionModel: Identifiable {
    let id: V2SessionID
    let scope: V2ClientScope
    let runtime = V2SessionRuntimeModel()
    let notices = SessionNoticeStore()
    private(set) var metadata: V2SessionMeta?
    private(set) var timeline: [V2TimelineItemModel] = []
    private(set) var connection = V2SessionConnectionState.inactive
    private(set) var network = V2NetworkStatus()
    private(set) var failure: V2ClientFailure?
    /// A restore-time notice (draft conflict, dropped attachments). Held
    /// separately from `failure` because update() resets that field from the
    /// observation error in the same main-actor turn, which erased the notice
    /// before SwiftUI could render it.
    private(set) var restoreNotice: String?
    /// The last failure of an action the person started (send, command).
    ///
    /// Kept apart from `failure`: the repository emits right after an action,
    /// and that emit publishes `observation.error == nil`, which used to erase
    /// the message before the toast could show it — a send failed silently.
    private(set) var actionFailure: V2ClientFailure?
    private(set) var hasOlderItems = false
    private(set) var hasNewerItems = false
    private(set) var isLoading = false
    private(set) var isLoadingHistory = false
    private(set) var isValid = true
    var isPerformingAction = false
    private(set) var pendingMessages: [V2PendingMessage] = []
    private(set) var awaitingReplyID: String?
    let composer = ComposerDraft()
    let attachmentPreviews = ChatAttachmentStore()
    var draft: String {
        get { composer.text }
        set { composer.text = newValue }
    }
    /// The draft as it stood when no input-method composition was running.
    ///
    /// Marked text is provisional: while a candidate bar is open the editor's
    /// text is pinyin, and an archive written then comes back as letters
    /// instead of the words the person typed.
    @ObservationIgnored private(set) var committedDraft = ""
    var draftAttachmentIDs: [V2AttachmentID] = []
    @ObservationIgnored private weak var repository: V2SessionRepository?
    @ObservationIgnored private var rowsByID: [V2TimelineItemID: V2TimelineItemModel] = [:]
    @ObservationIgnored private var sendTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var sendGeneration = 0

    init(id: V2SessionID, scope: V2ClientScope, repository: V2SessionRepository) {
        self.id = id; self.scope = scope; self.repository = repository
    }

    var canSend: Bool {
        isValid && runtime.allows("session.send_message")
            // An orphaned card (desktop answered, plugin stopped answering)
            // used to disable the composer indefinitely with no way out.
            && !notices.notices.contains { $0.blocks(id) && !$0.isStale() }
    }
    var hasLocalWork: Bool { !draft.isEmpty || !composer.attachments.isEmpty || !draftAttachmentIDs.isEmpty || !pendingMessages.isEmpty || notices.hasDraft }

    func connect() async {
        guard let repository, isValid else { return }
        for await _ in repository.observe(sessionId: id) {
            if Task.isCancelled { break }
        }
    }

    func load() async {
        guard let repository, isValid, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do { _ = try await repository.load(sessionId: id); if isValid { failure = nil } }
        catch { if isValid { failure = V2ClientFailure(error) } }
    }

    func refresh() async {
        guard let repository, isValid, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do { _ = try await repository.refresh(sessionId: id); if isValid { failure = nil } }
        catch { if isValid { failure = V2ClientFailure(error) } }
    }

    func loadOlder() async {
        guard let repository, isValid, !isLoadingHistory else { return }
        isLoadingHistory = true
        defer { isLoadingHistory = false }
        do { _ = try await repository.loadOlder(sessionId: id) }
        catch { if isValid { failure = V2ClientFailure(error) } }
    }

    func loadLatest() async {
        guard let repository, isValid, !isLoadingHistory else { return }
        isLoadingHistory = true
        defer { isLoadingHistory = false }
        do { _ = try await repository.loadLatest(sessionId: id) }
        catch { if isValid { failure = V2ClientFailure(error) } }
    }

    /// Explicit user action only. No outbox replay: clientMessageId correlates an echo
    /// but is not a promise of backend idempotency.
    @discardableResult func sendDraft(
        content: String? = nil,
        attachments selectedAttachments: [ChatAttachment]? = nil,
        upload: ((V2PendingMessage) async throws -> Void)? = nil
    ) async -> V2PendingMessage? {
        guard let repository, canSend else {
            failure = V2ClientFailure(kind: .unavailable, message: String(localized: "Wait for the session to reconnect before sending."))
            return nil
        }
        let content = content ?? draft
        let localAttachments = selectedAttachments ?? composer.attachments
        // The tray is the truth. `draftAttachmentIDs` is a mirror kept for
        // restored drafts, and removing a tile only touches the tray; sending
        // the mirror would deliver the file the person just deleted, and the
        // upload pass below cannot correct it once every file is uploaded.
        let attachments = localAttachments.compactMap { $0.uploaded?.fileId }
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty || !localAttachments.isEmpty else {
            failure = V2ClientFailure(V2BusinessError.emptyMessage)
            return nil
        }
        let pending = V2PendingMessage(id: UUID().uuidString, content: content, attachmentIDs: attachments,
                                      localAttachmentIDs: localAttachments.map(\.id), attachments: localAttachments)
        attachmentPreviews.remember(pending.attachments, clientID: pending.id)
        pendingMessages.append(pending); awaitingReplyID = pending.id
        // Detach only the submitted snapshot. A newer draft may already belong
        // to the editor by the time its upload or HTTP request finishes.
        if draft == content && composer.attachments.map(\.id) == pending.localAttachmentIDs && !composer.isComposing {
            composer.clear(); draftAttachmentIDs = []
        }
        repository.localWorkDidChange(sessionID: id)
        sendGeneration &+= 1
        let generation = sendGeneration
        let currentSend = Task { @MainActor in
            guard !Task.isCancelled, self.isValid else { return }
            await deliver(pending, content: content, repository: repository, upload: upload, generation: generation)
        }
        sendTasks[pending.id] = currentSend
        await currentSend.value
        sendTasks[pending.id] = nil
        return pending
    }

    /// Explicitly aborts an in-flight attachment upload/send. The staged
    /// bubble is removed and its content is handed back to the composer; this
    /// is a user request, not a delivery failure.
    func cancelSend(id: String) {
        guard let task = sendTasks[id],
              let pending = pendingMessages.first(where: { $0.id == id }),
              pending.delivery == .sending,
              pending.attachments.contains(where: { $0.uploaded == nil })
        else { return }
        task.cancel()
        // Clean up here as well: a task that was cancelled before it started
        // exits through its first guard without running deliver()'s catch.
        // When the composer already holds other input, leave the bubble in
        // place; deliver() marks it cancelled so the text can be recovered
        // instead of being silently dropped.
        guard draft.isEmpty, composer.attachments.isEmpty, !composer.isComposing else { return }
        pendingMessages.removeAll { $0.id == id }
        if awaitingReplyID == id { awaitingReplyID = nil }
        draft = pending.content; committedDraft = pending.content
        composer.attachments = pending.attachments; draftAttachmentIDs = pending.attachmentIDs
        pending.didRestoreDraft = true
        repository?.localWorkDidChange(sessionID: self.id)
    }

    private func deliver(
        _ pending: V2PendingMessage,
        content: String,
        repository: V2SessionRepository,
        upload: ((V2PendingMessage) async throws -> Void)?,
        generation: Int
    ) async {
        var didSubmit = false
        actionFailure = nil
        do {
            try await upload?(pending)
            guard isValid, !Task.isCancelled else { throw CancellationError() }
            attachmentPreviews.remember(pending.attachments, clientID: pending.id)
            // The staged bubble must be durable before the request leaves, but
            // only this session's archive needs writing, not every cached one.
            await repository.flushCache(sessionID: id)
            guard isValid, !Task.isCancelled else { throw CancellationError() }
            didSubmit = true
            _ = try await repository.send(sessionId: id, content: content, attachmentIDs: pending.attachmentIDs, clientMessageID: pending.id)
            guard isValid else { return }
            pending.update(.accepted)
            clearDraft(ifMatching: pending)
        } catch {
            guard isValid else { return }
            if awaitingReplyID == pending.id { awaitingReplyID = nil }
            let failure = V2ClientFailure(error)
            if failure.kind == .cancelled, !didSubmit {
                // Explicit Cancel during the upload. When the composer is
                // free the text goes back there and the bubble disappears; if
                // it already holds other input, keep the bubble as a
                // recoverable "已取消" record instead of dropping the text.
                if generation == sendGeneration && draft.isEmpty && composer.attachments.isEmpty && !composer.isComposing {
                    pendingMessages.removeAll { $0.id == pending.id }
                    draft = pending.content; committedDraft = pending.content
                    composer.attachments = pending.attachments; draftAttachmentIDs = pending.attachmentIDs
                    pending.didRestoreDraft = true
                    repository.localWorkDidChange(sessionID: id)
                    return
                }
                let cancelled = V2ClientFailure(kind: .cancelled, message: String(localized: "已取消"))
                pending.update(.rejected(cancelled))
                repository.localWorkDidChange(sessionID: id)
                return
            }
            actionFailure = failure
            pending.update(!didSubmit || V2ClientFailure.isDefiniteWriteRejection(error) ? .rejected(failure) : .uncertain(failure))
            if pending.delivery == .confirmed { clearDraft(ifMatching: pending) }
            else {
                self.failure = failure
                if generation == sendGeneration && draft.isEmpty && composer.attachments.isEmpty && !composer.isComposing {
                    draft = pending.content; committedDraft = pending.content
                    composer.attachments = pending.attachments; draftAttachmentIDs = pending.attachmentIDs
                    pending.didRestoreDraft = true
                }
            }
        }
        repository.localWorkDidChange(sessionID: id)
    }

    enum FailedSendRetry: Equatable {
        /// A definitely-rejected message was staged back into the composer;
        /// the caller may send it once for this explicit tap.
        case resend
        /// The write may already have reached the server, the composer holds
        /// other input, or this is a local creation. Only focus and explain.
        case manual
    }

    /// The inline "retry" action for a failed send.
    ///
    /// A write is never replayed silently: an uncertain outcome could produce
    /// a duplicate. Only a definitely-rejected message (and only when the
    /// composer is free) is moved back for the caller to send once; anything
    /// else just focuses the composer with an explanation.
    func prepareFailedSendRetry() -> FailedSendRetry? {
        // Another send is still in flight; retrying an older failure now could
        // deliver two turns out of order.
        guard !pendingMessages.contains(where: { $0.delivery == .sending || $0.delivery == .accepted }) else { return nil }
        guard let pending = pendingMessages.last(where: {
            switch $0.delivery {
            case .rejected, .uncertain: return true
            default: return false
            }
        }) else { return nil }
        let definitelyRejected: Bool
        if case .rejected = pending.delivery { definitelyRejected = true } else { definitelyRejected = false }
        let composerIsFree = draft.isEmpty && composer.attachments.isEmpty
        // The failure path may already have moved this exact message back into
        // the composer. That is not "the person typed something else", and the
        // retry must resend it rather than accuse them of editing the draft.
        let composerMatchesPending = matchesComposer(pending)
        if composerIsFree {
            draft = pending.content; committedDraft = pending.content
            composer.attachments = pending.attachments; draftAttachmentIDs = pending.attachmentIDs
            pending.didRestoreDraft = true
            repository?.draftDidChange(sessionID: id)
        }
        composer.isFocused = true
        if definitelyRejected, composerIsFree || composerMatchesPending, !isLocalCreation {
            // This bubble is replaced by the send the caller is about to make.
            pendingMessages.removeAll { $0.id == pending.id }
            repository?.localWorkDidChange(sessionID: id)
            return .resend
        }
        restoreNotice = definitelyRejected
            ? String(localized: "输入框已有其他内容，请确认后再发送。")
            : String(localized: "发送结果未知，请确认内容后手动点发送。")
        return .manual
    }

    /// True when the composer holds exactly this pending message because the
    /// failure path (or an archive restore) put it there, not because the
    /// person typed something new.
    private func matchesComposer(_ pending: V2PendingMessage) -> Bool {
        pending.didRestoreDraft
            && draft == pending.content
            && draftAttachmentIDs == pending.attachmentIDs
            && composer.attachments.map(\.id) == pending.localAttachmentIDs
    }

    /// An explicit UI action may dismiss a reviewed outcome; it never resends it.
    func clearRestoreNotice() { restoreNotice = nil }

    func dismissPendingMessage(id: String) {
        pendingMessages.removeAll { $0.id == id && $0.delivery != .sending }
        repository?.localWorkDidChange(sessionID: self.id)
    }

    func update(_ observation: V2SessionObservation, network: V2NetworkStatus) {
        guard isValid else { return }
        let data = observation.data
        if metadata != data?.session { metadata = data?.session }
        if connection != observation.connection { connection = observation.connection }
        if self.network != network { self.network = network }
        if failure != observation.error { failure = observation.error }
        // Captured before runtime.update() below: whether the agent stopped
        // without replying depends on the status it left, not just the new one.
        let previousStatus = runtime.state?.status
        if runtime.update(data, connected: connection == .connected) { notices.update(runtime.notices, sessionID: id) }
        if hasOlderItems != (data?.hasOlderItems ?? false) { hasOlderItems = data?.hasOlderItems ?? false }
        if hasNewerItems != (data?.hasNewerItems ?? false) { hasNewerItems = data?.hasNewerItems ?? false }
        // A streamed token updates one existing row. Keep the id index across
        // ticks and only republish the array when membership or order changed.
        let items = data?.items ?? []
        var rows: [V2TimelineItemModel] = []
        rows.reserveCapacity(items.count)
        var orderChanged = items.count != timeline.count
        for (index, item) in items.enumerated() {
            let row: V2TimelineItemModel
            if let existing = rowsByID[item.id] {
                row = existing
                existing.update(item)
            } else {
                row = V2TimelineItemModel(item)
                rowsByID[item.id] = row
            }
            if !orderChanged, timeline[index] !== row { orderChanged = true }
            rows.append(row)
        }
        if orderChanged {
            timeline = rows
            rowsByID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        }
        if !pendingMessages.isEmpty { for item in items { confirmEcho(item) } }
        if let id = awaitingReplyID, let data {
            let status = data.state?.status ?? .unknown
            // The runtime spells the terminal states stopping/disconnected; a
            // turn that ends without producing a reply (cancel, stop, crash)
            // used to leave the "waiting for reply" label up forever.
            let settled: Set<V2RuntimeStatus> = [.waitingApproval, .idle, .stopping, .disconnected]
            let statusChanged = previousStatus.map { $0 != status } ?? false
            let agentStarted = data.liveStateIsFresh && [.running, .waiting, .pending, .error].contains(status)
            let user = data.items.first { $0.role == .user && $0.source["clientMessageId"]?.stringValue == id }
            let hasReply = user.map { user in data.items.contains { $0.orderSeq > user.orderSeq && $0.role != .user && $0.type != .turnStart } } ?? false
            // An already-settled status at send time must not clear the label
            // before the agent has even started; require a transition (or an
            // authoritative echo showing the turn did not run).
            let didSettle = settled.contains(status) && (statusChanged || user != nil)
            if didSettle || agentStarted || hasReply { awaitingReplyID = nil }
        }
    }

    func confirmEcho(_ item: V2TimelineItem) {
        guard item.sessionId == id, item.type == .message, item.role == .user,
              let clientID = item.source["clientMessageId"]?.stringValue,
              let pending = pendingMessages.first(where: { $0.id == clientID }) else { return }
        pending.update(.confirmed)
        clearDraft(ifMatching: pending)
        pendingMessages.removeAll { $0.id == clientID }
    }

    var isLocalCreation: Bool { id.hasPrefix("local:") }
    func stage(_ pending: V2PendingMessage) {
        guard isValid, !pendingMessages.contains(where: { $0.id == pending.id }) else { return }
        pendingMessages.append(pending)
        attachmentPreviews.remember(pending.attachments, clientID: pending.id)
        repository?.localWorkDidChange(sessionID: id)
    }
    func restoreDraft(from pending: V2PendingMessage) -> Bool {
        guard isValid, composer.text.isEmpty, composer.attachments.isEmpty else { return false }
        draft = pending.content; committedDraft = pending.content
        composer.attachments = pending.attachments; draftAttachmentIDs = pending.attachmentIDs
        pending.didRestoreDraft = true
        composer.isFocused = true
        repository?.draftDidChange(sessionID: id)
        return true
    }

    func restoreLocal(_ archive: V2SessionArchive) {
        guard isValid else { return }
        guard !hasLocalWork else {
            // The person typed before the cached archive arrived. Their words
            // win, but an older draft existed and silently dropping it would
            // look like the app lost their text.
            if !archive.draft.isEmpty, archive.draft != draft {
                restoreNotice = String(localized: "上一次保存的草稿没有恢复，因为你已经开始输入。")
            }
            return
        }
        if let previews = archive.previews { attachmentPreviews.restore(previews) }
        draft = archive.draft; committedDraft = archive.draft
        composer.attachments = archive.draftAttachments
        if let dropped = archive.droppedDraftAttachments, !dropped.isEmpty {
            // Saying so is the only honest option: those bytes were never
            // stored, and the tray must not pretend otherwise.
            restoreNotice = String(localized: "部分附件太大，未能随草稿保存，请重新选择。")
        }
        draftAttachmentIDs = archive.draftAttachments.compactMap { $0.uploaded?.fileId }
        pendingMessages = archive.pending.map { value in
            let pending = V2PendingMessage(id: value.id, content: value.content, attachmentIDs: value.attachmentIDs,
                localAttachmentIDs: value.attachments.map(\.id), attachments: value.attachments)
            let failure = V2ClientFailure(kind: .unavailable, message: value.error ?? String(localized: "上次发送的结果尚未确认，正在同步记录。请确认后再重试。"))
            pending.update(value.rejected ? .rejected(failure) : .uncertain(failure))
            attachmentPreviews.remember(value.attachments, clientID: value.id)
            return pending
        }
    }

    func invalidate() {
        sendGeneration &+= 1
        for task in sendTasks.values { task.cancel() }
        sendTasks.removeAll()
        runtime.update(nil, connected: false)
        metadata = nil; timeline = []; rowsByID = [:]; pendingMessages = []; awaitingReplyID = nil; draft = ""; draftAttachmentIDs = []
        composer.invalidate()
        attachmentPreviews.clear()
        notices.clear()
        connection = .inactive; isValid = false; repository = nil
    }

    /// Records a draft edit for persistence.
    func draftDidChange() {
        if !composer.isComposing { committedDraft = composer.text }
        repository?.draftDidChange(sessionID: id)
    }

    private func clearDraft(ifMatching pending: V2PendingMessage) {
        if pending.didRestoreDraft, draft == pending.content && draftAttachmentIDs == pending.attachmentIDs,
           composer.attachments.map(\.id) == pending.localAttachmentIDs {
            composer.clear(); draftAttachmentIDs = []
        }
    }
}
