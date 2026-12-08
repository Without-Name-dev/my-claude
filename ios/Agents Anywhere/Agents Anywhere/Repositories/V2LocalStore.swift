import Foundation

/// Why a write did not land. `tooLarge` is permanent for the same payload;
/// retrying it only re-encodes a multi-megabyte archive on a timer, so callers
/// must stop scheduling instead of treating it like a transient disk error.
nonisolated enum V2LocalSaveOutcome: Equatable, Sendable {
    case saved
    /// The encoded payload exceeded the per-file ceiling.
    case tooLarge
    /// Disk full, sandbox unavailable, or the store was closed mid-write.
    case failed
}

/// Serial, bounded disk I/O off the main actor. Account invalidation closes this
/// handle before deleting it, so an in-flight save cannot recreate signed-out data.
actor V2LocalStore {
    private struct Envelope<Value: Codable>: Codable { let version: Int; let value: Value }
    private let directory: URL
    private var valid = true
    private var removedSessions: Set<String> = []
    private var savesSinceTrim = 0
    private let maximumSessions: Int

    init(directory: URL, maximumSessions: Int = 8) { self.directory = directory; self.maximumSessions = maximumSessions }
    func dashboard() -> V2DashboardArchive? { read("dashboard", as: V2DashboardArchive.self) }
    func session(_ id: String) -> V2SessionArchive? { read(sessionKey(id), as: V2SessionArchive.self) }
    /// Decodes the archived timeline here, off the main actor; a malformed item
    /// is skipped instead of discarding the whole session.
    func restoreSession(_ id: String) -> V2SessionRestore? {
        guard let archive = session(id) else { return nil }
        return V2SessionRestore(archive: archive, items: archive.items.compactMap { try? V2TimelineItem(json: $0) })
    }
    /// Returns whether the archive was written, so a refused write can be
    /// retried instead of silently leaving an older cache on disk.
    @discardableResult
    func saveDashboard(_ value: V2DashboardArchive) -> Bool { write(value, key: "dashboard") == .saved }
    /// Distinguishes an oversized payload (permanent for this content) from a
    /// transient disk failure, so a retrying caller can back off and stop.
    @discardableResult
    func saveSession(_ value: V2SessionArchive) -> V2LocalSaveOutcome {
        guard !removedSessions.contains(value.session.id) else { return .failed }
        let key = sessionKey(value.session.id)
        // A new archive can exceed the session cap on its own; rewriting an
        // existing one cannot. Checked before the write so the trim below still
        // runs after the bytes are safely on disk.
        let isNew = !FileManager.default.fileExists(atPath: url(key).path)
        // Ensure pending writes complete before trim can delete them
        let outcome = write(value, key: key)
        guard outcome == .saved else { return outcome }
        savesSinceTrim += 1
        if isNew || savesSinceTrim >= 20 { trim(); savesSinceTrim = 0 }
        return .saved
    }
    func removeSession(_ id: String) { removedSessions.insert(id); try? FileManager.default.removeItem(at: url(sessionKey(id))) }
    /// Lifts an earlier removal when the same server session is opened again
    /// (for example after an archive/restore). Without an explicit release the
    /// id stayed unwritable for the lifetime of this store.
    func allowSession(_ id: String) { removedSessions.remove(id) }
    func close(removing: Bool) {
        valid = false
        if removing { try? FileManager.default.removeItem(at: directory) }
    }
    private func read<Value: Codable>(_ key: String, as: Value.Type) -> Value? {
        guard valid else { return nil }
        let location = url(key)
        guard let size = try? location.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 64 * 1024 * 1024,
              let bytes = try? Data(contentsOf: location),
              let envelope = try? JSONDecoder().decode(Envelope<Value>.self, from: bytes), envelope.version == 1 else { return nil }
        return envelope.value
    }
    @discardableResult
    private func write<Value: Codable>(_ value: Value, key: String) -> V2LocalSaveOutcome {
        guard valid, let bytes = try? JSONEncoder().encode(Envelope(version: 1, value: value)) else { return .failed }
        guard bytes.count <= 64 * 1024 * 1024 else { return .tooLarge }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var folder = directory; var values = URLResourceValues(); values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            #if os(iOS)
            try bytes.write(to: url(key), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try bytes.write(to: url(key), options: .atomic)
            #endif
            return .saved
        } catch { return .failed } // A full/unavailable disk must not prevent reading or sending.
    }
    private func trim() {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) else { return }
        let sessions = files.filter { $0.lastPathComponent.hasPrefix("session-") }.sorted {
            (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                > (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        var bytes = 0
        for (index, file) in sessions.enumerated() {
            bytes += (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if index >= maximumSessions || bytes > 128 * 1024 * 1024 { try? FileManager.default.removeItem(at: file) }
        }
    }
    private func sessionKey(_ id: String) -> String { "session-" + V2RestorationStore.digest(id) }
    private func url(_ key: String) -> URL { directory.appendingPathComponent(key + ".json") }
}
