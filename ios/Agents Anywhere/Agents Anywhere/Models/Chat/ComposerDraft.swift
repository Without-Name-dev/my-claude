import Foundation
import Observation

nonisolated struct ChatAttachment: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let data: Data
    let mediaType: String
    let previewData: Data?
    var uploaded: V2AttachmentReference?

    init(id: String = UUID().uuidString, name: String, data: Data, mediaType: String, previewData: Data? = nil) {
        self.id = id; self.name = name; self.data = data; self.mediaType = mediaType
        self.previewData = previewData
    }

    var isImage: Bool { mediaType.hasPrefix("image/") }
    @MainActor var local: V2LocalAttachment {
        V2LocalAttachment(fileId: id, name: name, mediaType: mediaType, data: data, sha256: nil)
    }
}

/// The editor owns marked-text state; the account/session owns the draft lifetime.
@MainActor @Observable
final class ComposerDraft {
    private(set) var isValid = true
    var text = ""
    var attachments: [ChatAttachment] = []
    var isFocused = false
    var isComposing = false
    /// The editor's last measured height. A new line changed the composer's
    /// footprint in one frame because no animation value covered it; the
    /// composer animates on this instead, and the transcript's inset follow
    /// tracks each animated frame.
    var measuredEditorHeight: CGFloat = 0

    /// Attachment imports belong to the draft, not to the composer view: the
    /// page can be rebuilt (selection, split view, keyboard host) while a
    /// picker is still copying files, and a view-local counter would then
    /// forget both the spinner and the send block. Switching back to the
    /// session still shows "importing" and still refuses to send.
    private(set) var importCount = 0
    /// Bumped to abandon the current batch. Import tasks keep their own epoch
    /// and drop their results after a cancel without touching the new batch.
    private(set) var importEpoch = 0
    /// Failure text for the current batch. It lives on the draft, not in the
    /// composer view, so a page rebuild during an import neither loses the
    /// message nor the retry affordance.
    var attachmentError: String?

    var isImporting: Bool { importCount > 0 }
    /// An import in flight keeps the composer capsule open even when the
    /// editor lost focus while the picker was up, so the progress row stays
    /// inside the expanded glass instead of collapsing around it.
    var isExpanded: Bool { isFocused || !text.isEmpty || !attachments.isEmpty || isImporting }
    var hasSendableContent: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty }
    var canAttemptSend: Bool { !isComposing && hasSendableContent }

    @discardableResult
    func beginImport() -> Int { importCount += 1; return importEpoch }
    func finishImport(_ epoch: Int) { guard epoch == importEpoch else { return }; importCount = max(0, importCount - 1) }
    func isCurrentImport(_ epoch: Int) -> Bool { epoch == importEpoch }
    /// Explicit cancel from the tray. Results already in flight are discarded;
    /// send is enabled again immediately.
    func cancelImports() { importEpoch &+= 1; importCount = 0 }
    /// Abandons the batch after a timeout, publishing the reason. Bumping the
    /// epoch makes the still-running task's later checks fail, so a stalled
    /// provider cannot write its results back into the tray.
    func failImport(_ epoch: Int, message: String) {
        guard epoch == importEpoch else { return }
        importEpoch &+= 1
        importCount = 0
        attachmentError = message
    }

    func clear() { text = ""; attachments = []; isComposing = false; attachmentError = nil }
    func invalidate() { clear(); isFocused = false; isValid = false; cancelImports() }
}
