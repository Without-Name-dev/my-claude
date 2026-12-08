// Standalone check that a removed session can be explicitly re-allowed.
// Compile with Swift 6.2:
// swiftc -o /tmp/local-store-check \
//   'Agents Anywhere/Agents Anywhere/Domain/Common/JSONValue.swift' \
//   'Agents Anywhere/Agents Anywhere/Repositories/V2LocalStore.swift' \
//   Tests/V2LocalStoreRemovalChecks.swift
// /tmp/local-store-check
import Foundation

// Minimal stand-ins for the archive types; V2LocalStore is the real file.
struct V2SessionArchive: Codable {
    struct Session: Codable { let id: String }
    let session: Session
    let items: [JSONValue]
}
struct V2DashboardArchive: Codable {}
struct V2TimelineItem {
    init(json: JSONValue) throws {}
}
struct V2SessionRestore {
    let archive: V2SessionArchive
    let items: [V2TimelineItem]
}
enum V2RestorationStore {
    nonisolated static func digest(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? value
    }
}

@main
struct V2LocalStoreRemovalChecks {
    static func main() async {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aa-local-store-check-\(UUID().uuidString)")
        let store = V2LocalStore(directory: directory)
        let archive = V2SessionArchive(session: .init(id: "session-a"), items: [])

        await store.removeSession("session-a")
        let refused = await store.saveSession(archive)
        precondition(refused == .failed, "a removed id must not be writable")

        // Explicit release: the same server session may come back after an
        // archive/restore cycle and must be persistable again.
        await store.allowSession("session-a")
        let saved = await store.saveSession(archive)
        precondition(saved == .saved, "an explicitly released id must save again")
        let restored = await store.restoreSession("session-a")
        precondition(restored?.archive.session.id == "session-a")

        try? FileManager.default.removeItem(at: directory)
        print("Local store removal checks passed")
    }
}
