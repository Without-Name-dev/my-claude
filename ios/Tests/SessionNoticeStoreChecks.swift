// Standalone checks for notice expiry and snapshot de-duplication.
// Compile with Swift 6.2:
// swiftc -o /tmp/notice-store-check \
//   'Agents Anywhere/Agents Anywhere/Domain/Common/JSONValue.swift' \
//   'Agents Anywhere/Agents Anywhere/Domain/Common/V2Timestamp.swift' \
//   'Agents Anywhere/Agents Anywhere/Domain/Runtime/V2RuntimeNotice.swift' \
//   'Agents Anywhere/Agents Anywhere/Models/Chat/SessionNoticeStore.swift' \
//   Tests/SessionNoticeStoreChecks.swift
// /tmp/notice-store-check
import Foundation

typealias V2SessionID = String
typealias V2NoticeID = String

// Minimal stand-ins for the service/form types this check does not exercise.
struct V2ClientFailure {
    let code: String?
    let message: String
    init(_ error: Error) { code = nil; message = error.localizedDescription }
    static func isDefiniteWriteRejection(_ error: Error) -> Bool { false }
}
struct NoticeInputForm: Hashable {
    let actionID: String?
    init(_ notice: V2RuntimeNotice) { actionID = nil }
    func payload(choices: [String: Set<String>], custom: [String: String]) -> JSONValue? { nil }
}
struct NoticeActionForm {
    init?(schema: JSONValue, uiSchema: JSONValue?) { return nil }
    func payload(_ fields: [String: JSONValue]) -> JSONValue? { nil }
}

private func makeNotice(
    id: String = "n1",
    status: String = "open",
    revision: Int = 1,
    expiresAt: String? = nil,
    blocking: Bool = true
) -> V2RuntimeNotice {
    let expiry = expiresAt.map { "\"\($0)\"" } ?? "null"
    let blockingJSON = blocking
        ? "{\"scope\":\"session\",\"targetId\":\"s1\"}"
        : "null"
    let json = """
    {"noticeId":"\(id)","type":"interaction","sessionId":"s1","title":"Approve?",
     "status":"\(status)","revision":\(revision),"expiresAt":\(expiry),
     "blocking":\(blockingJSON),"createdAt":"2026-01-01T00:00:00Z"}
    """
    return try! JSONDecoder().decode(V2RuntimeNotice.self, from: Data(json.utf8))
}

@MainActor
private func checkExpiryAndDeduplication() {
    let store = SessionNoticeStore()
    let expired = makeNotice(expiresAt: "2020-01-01T00:00:00Z")
    let live = makeNotice(id: "n2")

    store.update([expired, live], sessionID: "s1")
    precondition(store.notices.count == 2)
    let expiredModel = store.notices.first { $0.id == "n1" }!
    let liveModel = store.notices.first { $0.id == "n2" }!
    precondition(!expiredModel.blocks("s1"), "an expired blocking notice must not disable sending")
    precondition(liveModel.blocks("s1"), "an unexpired blocking notice still blocks")
    precondition(expiredModel.blocks("s1", at: Date(timeIntervalSince1970: 0)),
        "an explicit clock before the expiry must still block")

    // The same notice arriving twice in one snapshot is one row, and the later
    // revision wins.
    store.update([makeNotice(revision: 1), makeNotice(revision: 2)], sessionID: "s1")
    precondition(store.notices.count == 1, "duplicate ids must collapse to one row")
    precondition(store.notices[0].notice.revision == 2, "the newest revision must win")
}

@main
struct SessionNoticeStoreChecks {
    @MainActor static func main() {
        checkExpiryAndDeduplication()
        print("Session notice store checks passed")
    }
}
