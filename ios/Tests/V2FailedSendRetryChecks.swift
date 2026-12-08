// Standalone checks for the failed-send retry decision.
// Compile with Swift 6.2:
// swiftc -o /tmp/failed-send-retry-check \
//   'Agents Anywhere/Agents Anywhere/Models/Session/V2SessionModel.swift' \
//   Tests/V2FailedSendRetryChecks.swift
// /tmp/failed-send-retry-check
import Foundation

#if os(Linux)
extension String { init(localized value: String) { self = value } }
#endif

// Minimal stand-ins for the model's collaborators. Only the retry decision is
// exercised; no request, socket or archive is involved.
typealias V2SessionID = String
typealias V2AttachmentID = String

struct V2ClientScope {}
enum JSONValue: Equatable {
    case null, string(String), object([String: JSONValue])
    var stringValue: String? { if case let .string(value) = self { return value }; return nil }
    subscript(key: String) -> JSONValue? { if case let .object(values) = self { return values[key] }; return nil }
}
struct V2RuntimeNotice: Equatable { let id: String; let revision: Int }
struct V2RuntimeState: Equatable { let status: V2RuntimeStatus }
enum V2RuntimeStatus: Hashable { case idle, waiting, waitingApproval, pending, running, stopping, blocked, error, disconnected, unknown }
struct V2CapabilityID: Hashable {
    let rawValue: String
    init(stringLiteral value: String) { rawValue = value }
}
struct V2RuntimeCapabilitySnapshot: Equatable {
    struct Capability: Equatable { var supported = true; var available = true; var allowed = true }
    var capabilities: [String: Capability] = [:]
    func capability(id: V2CapabilityID) -> Capability? { capabilities[id.rawValue] }
}
struct V2RuntimeActionResponse {}
struct V2AttachmentReference: Hashable { let fileId: String }
struct ChatAttachment: Hashable {
    let id: String
    var uploaded: V2AttachmentReference? = nil
}
struct V2SessionMeta: Equatable {}

enum V2BusinessError: Error { case emptyMessage }

struct V2ClientFailure: Error, Hashable {
    enum Kind: Hashable { case offline, transient, authentication, unavailable, rejected, cancelled, invalidResponse }
    let kind: Kind
    let message: String
    let code: String?
    init(kind: Kind, message: String, code: String? = nil) {
        self.kind = kind; self.message = message; self.code = code
    }
    init(_ error: Error) {
        kind = .transient; message = error.localizedDescription; code = nil
    }
    static func isDefiniteWriteRejection(_ error: Error) -> Bool { false }
}

struct V2TimelineItemID: Hashable { let raw: String }
struct V2TimelineItem: Equatable {
    enum Kind: Equatable { case message, turnStart, tool }
    enum Role: Equatable { case user, assistant }
    let id: V2TimelineItemID
    var sessionId: String = ""
    var type: Kind = .message
    var role: Role = .assistant
    var source: JSONValue = .null
    var orderSeq = 0
}
struct V2SessionData {
    var session = V2SessionMeta()
    var items: [V2TimelineItem] = []
    var state: V2RuntimeState?
    var capabilities = V2RuntimeCapabilitySnapshot()
    var notices: [V2RuntimeNotice] = []
    var liveStateIsFresh = false
}
enum V2SessionConnectionState: Equatable {
    case inactive, connecting, connected, reconnecting, offline
    case failed(String)
}
struct V2NetworkStatus: Equatable {
    enum Availability: Equatable { case unknown, online, offline }
    var availability: Availability = .unknown
}
struct V2SessionObservation {
    let sessionId: V2SessionID
    let data: V2SessionData?
    let connection: V2SessionConnectionState
    let error: V2ClientFailure?
}

@MainActor final class SessionNoticeStore {
    struct Notice {
        let id: String
        func blocks(_ sessionID: String) -> Bool { false }
        func isStale() -> Bool { false }
    }
    var notices: [Notice] = []
    var hasDraft = false
    func update(_ values: [V2RuntimeNotice], sessionID: String) {}
    func clear() {}
}
@MainActor final class ComposerDraft {
    var text = ""
    var attachments: [ChatAttachment] = []
    var isComposing = false
    var isFocused = false
    func clear() { text = ""; attachments = [] }
    func invalidate() {}
}
@MainActor final class ChatAttachmentStore {
    func remember(_ attachments: [ChatAttachment], clientID: String) {}
    func restore(_ previews: Int) {}
    func clear() {}
}
struct V2SessionArchive {
    struct Pending {
        let id: String
        let content: String
        let attachmentIDs: [V2AttachmentID]
        let attachments: [ChatAttachment]
        let error: String?
        let rejected: Bool
    }
    var draft = ""
    var previews: Int?
    var draftAttachments: [ChatAttachment] = []
    var droppedDraftAttachments: [String]?
    var pending: [Pending] = []
}
@MainActor final class V2SessionRepository {
    func observe(sessionId: V2SessionID) -> AsyncStream<V2SessionObservation> { AsyncStream { _ in } }
    func load(sessionId: V2SessionID) async throws -> V2SessionData { fatalError() }
    func refresh(sessionId: V2SessionID) async throws -> V2SessionData { fatalError() }
    func loadOlder(sessionId: V2SessionID) async throws -> V2SessionData { fatalError() }
    func loadLatest(sessionId: V2SessionID) async throws -> V2SessionData { fatalError() }
    func send(sessionId: V2SessionID, content: String, attachmentIDs: [V2AttachmentID],
              clientMessageID: String) async throws -> V2RuntimeActionResponse { V2RuntimeActionResponse() }
    func flushCache(sessionID: V2SessionID? = nil) async {}
    func draftDidChange(sessionID: V2SessionID) {}
    func localWorkDidChange(sessionID: V2SessionID) {}
}

@main
struct V2FailedSendRetryChecks {
    @MainActor static func makeModel(id: String = "session") -> (V2SessionModel, V2SessionRepository) {
        let repository = V2SessionRepository()
        return (V2SessionModel(id: id, scope: V2ClientScope(), repository: repository), repository)
    }

    @MainActor static func addRejected(_ model: V2SessionModel, id: String, content: String) -> V2PendingMessage {
        let pending = V2PendingMessage(id: id, content: content, attachmentIDs: [], localAttachmentIDs: [], attachments: [])
        model.stage(pending)
        pending.update(.rejected(V2ClientFailure(kind: .rejected, message: "rejected")))
        return pending
    }

    @MainActor static func main() {
        // 1. The failure path already restored exactly this message: retrying
        //    must resend it and drop the old bubble, not claim an edit conflict.
        let (auto, _) = makeModel()
        let first = addRejected(auto, id: "p1", content: "hello")
        auto.draft = "hello"
        first.didRestoreDraft = true
        let autoResult = auto.prepareFailedSendRetry()
        precondition(autoResult == .resend, "an auto-restored matching draft must resend")
        precondition(auto.pendingMessages.isEmpty, "the replaced bubble must be removed")

        // 2. The person really typed something else: manual, with the edited
        //    draft left untouched.
        let (edited, _) = makeModel()
        _ = addRejected(edited, id: "p2", content: "hello")
        edited.draft = "a different message"
        let editedResult = edited.prepareFailedSendRetry()
        precondition(editedResult == .manual, "a genuinely different draft is manual")
        precondition(edited.draft == "a different message", "the typed draft must not be overwritten")
        precondition(edited.restoreNotice != nil)

        // 3. An uncertain outcome is never resent automatically, even when the
        //    composer holds the same text (it may already be on the server).
        let (uncertain, _) = makeModel()
        let pending = V2PendingMessage(id: "p3", content: "maybe sent", attachmentIDs: [], localAttachmentIDs: [], attachments: [])
        uncertain.stage(pending)
        pending.update(.uncertain(V2ClientFailure(kind: .transient, message: "timeout")))
        uncertain.draft = "maybe sent"
        pending.didRestoreDraft = true
        precondition(uncertain.prepareFailedSendRetry() == .manual, "uncertain writes stay manual")
        precondition(uncertain.pendingMessages.count == 1, "an uncertain bubble is kept")

        // 4. A local (not yet created) session keeps the creation path even
        //    when the composer text matches.
        let (local, _) = makeModel(id: "local:session")
        let localPending = addRejected(local, id: "p4", content: "hello")
        local.draft = "hello"
        localPending.didRestoreDraft = true
        precondition(local.isLocalCreation)
        precondition(local.prepareFailedSendRetry() == .manual, "local creation is never resent inline")
        precondition(local.pendingMessages.count == 1, "the local creation bubble is kept")

        print("Failed send retry checks passed")
    }
}
