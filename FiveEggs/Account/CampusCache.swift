import CryptoKit
import Darwin
import Foundation
import Synchronization

/// The account-local facade. It is safe to retain from the MainActor; all expensive
/// work runs on `storage` and never hops back to the UI actor.
actor CampusCache {
    let studentID: String
    let root: URL

    static let didWrite = Notification.Name("CampusCache.didWrite")
    static let didClear = Notification.Name("CampusCache.didClear")
    /// Process-wide clear epoch. The box synchronizes access to this one counter.
    private static let generationBox = CampusCacheGenerationBox()
    private var storage: CampusCacheStorage

    init(
        studentID: String,
        root: URL = URL.applicationSupportDirectory.appending(path: "CampusCache-v1", directoryHint: .isDirectory)
    ) {
        self.studentID = studentID
        self.root = root
        self.storage = CampusCacheStorage(studentID: studentID, root: root)
    }

    static var generation: Int {
        generationBox.current
    }

    /// Clears this device only. Cloud copies are untouched, so a later sync can restore the
    /// entries; the epoch bump still invalidates every in-flight write and sync snapshot.
    func clear() async throws {
        try Task.checkCancellation()
        try storage.clear()
        AppDebug.log("cache.clear local")
        _ = Self.generationBox.advance()
        await postClearNotification(storage.state())
        await postWriteNotification()
    }

    /// Clears this device and queues a deletion for the next successful CloudKit exchange.
    func clearAllSynced() async throws {
        try Task.checkCancellation()
        try storage.clear(allSynced: true)
        AppDebug.log("cache.clear synced")
        _ = Self.generationBox.advance()
        await postClearNotification(storage.state())
        await postWriteNotification()
    }

    func read<Value: Decodable & Sendable, Query: Encodable & Sendable>(
        _ type: Value.Type, key: String, query: Query
    ) async -> Value? {
        guard !Task.isCancelled else { return nil }
        let value = storage.read(type, key: key, query: query)
        AppDebug.log("cache.read \(Value.self) hit=\(value != nil)")
        return value
    }

    /// Only automatic reads of known tools may skip revalidation. Read the date
    /// and decoded value in one actor turn so a concurrent write cannot mix versions.
    func toolSnapshot<Value: Decodable & Sendable, Query: Encodable & Sendable>(
        _ type: Value.Type, key: String, query: Query, now: Date = .now
    ) -> (value: Value, fresh: Bool, updatedAt: Date?)? {
        guard !Task.isCancelled, let value = storage.read(type, key: key, query: query) else { return nil }
        let date = storage.modificationDate(key: key, query: query)
        let lifetime: TimeInterval
        switch key {
        case "notices.page", "exams.schedule", "grades.results", "library.loans", "library.statistics": lifetime = 60
        case "exams.options.v2", "grades.options.v2", "credits.v2", "second-class",
             "library.booklists", "library.booklist-info", "notices.detail", "notices.pdf": lifetime = 300
        case "training-plan": lifetime = 900
        default: return (value, false, date)
        }
        guard let date else { return (value, false, nil) }
        return (value, (0..<lifetime).contains(now.timeIntervalSince(date)), date)
    }

    func removeChaoxingTasks() async throws {
        try storage.removeChaoxingTasks()
        await postWriteNotification()
    }

    func modificationDate<Query: Encodable & Sendable>(key: String, query: Query) async -> Date? {
        guard !Task.isCancelled else { return nil }
        return storage.modificationDate(key: key, query: query)
    }

    func latestWriteDate() async -> Date? {
        guard !Task.isCancelled else { return nil }
        return storage.fileSummary()?.latest
    }

    func fileSize() -> Int64? {
        storage.fileSummary()?.bytes
    }

    // MARK: - 跨设备迁移
    //
    // 本机缓存用设备绑定的密钥加密，密文不能直接搬到另一台设备。导出时解密成明文 JSON，
    // 以「相对路径 → 明文」打包；导入端再用本机密钥重新加密落到同样的相对路径。

    typealias Export = CampusCacheStorage.Export

    /// Reuses the last export until a write/import/clear changes this cache's
    /// revision. This keeps the 60-second sync loop from repeatedly walking and
    /// decrypting an unchanged account directory.
    func exportForSync() async -> Export? {
        guard !Task.isCancelled else { return nil }
        return storage.exportForSync()
    }

    func syncMetadata(expected: State) throws -> SyncMetadata {
        try Task.checkCancellation()
        guard expected.generation == storage.state().generation else { throw CancellationError() }
        return try storage.syncMetadata()
    }

    /// Applies an epoch change and imports entries within a single actor turn.
    @discardableResult
    func importFromSync(
        _ export: Export, expected: State? = nil, acknowledgedClear: UUID? = nil
    ) async throws -> State {
        try Task.checkCancellation()
        let before = storage.state()
        guard expected == nil || expected?.generation == before.generation else { throw CancellationError() }
        let changed = try storage.importFromSync(export, acknowledgedClear: acknowledgedClear)
        let after = storage.state()
        if before.generation != after.generation { _ = Self.generationBox.advance() }
        if changed { await postWriteNotification() }
        return after
    }

    func restoreFromCloud() async throws {
        try storage.restoreFromCloud()
        await postWriteNotification()
    }

    func writeFromSync<Value: Encodable & Sendable, Query: Encodable & Sendable>(
        _ value: Value, key: String, query: Query, modifiedAt: Date, expected: State
    ) async throws -> Bool {
        try Task.checkCancellation()
        guard expected.generation == storage.state().generation else { throw CancellationError() }
        let metadata = try storage.syncMetadata()
        if metadata.pendingClear != nil || metadata.clearedAt.map({ modifiedAt <= $0 }) == true {
            return false
        }
        if let localDate = storage.modificationDate(key: key, query: query), localDate >= modifiedAt {
            return false
        }
        return await write(value, key: key, query: query, modifiedAt: modifiedAt, expected: expected)
    }

    struct SyncMetadata: Codable, Sendable {
        var epoch: UInt64 = 0
        var clearedAt: Date?
        var pendingClear: UUID?
    }

    /// Writes only if the cache has not been cleared since `expected` was taken. The check and
    /// the write both run inside this actor's isolated section, so a `clear()` can never land
    /// between them and let a stale result back in.
    @discardableResult
    func write<Value: Encodable & Sendable, Query: Encodable & Sendable>(
        _ value: Value, key: String, query: Query, modifiedAt: Date? = nil, expected: State? = nil
    ) async -> Bool {
        guard !Task.isCancelled else { return false }
        let written = storage.write(value, key: key, query: query, modifiedAt: modifiedAt, expected: expected)
        AppDebug.log("cache.write \(Value.self) saved=\(written)")
        guard written else { return false }
        await postWriteNotification()
        return true
    }

    /// A snapshot of revision and clear epoch, captured without disk I/O.
    /// Use this before a long request and compare with the current value before
    /// storing the response.
    func state() async -> State {
        storage.state()
    }

    @MainActor
    private func postClearNotification(_ state: State) {
        NotificationCenter.default.post(name: Self.didClear, object: studentID, userInfo: ["state": state])
    }

    /// Notification subscribers update SwiftUI state, so delivery must be on the
    /// MainActor even though the disk mutation itself runs in this actor.
    @MainActor
    private func postWriteNotification() {
        NotificationCenter.default.post(name: Self.didWrite, object: studentID)
    }

    struct State: Equatable, Sendable {
        let revision: UInt64
        let generation: UInt64
    }

    /// Actor methods execute serially on a background executor. Keeping the
    /// synchronous storage operation in this actor section prevents concurrent
    /// revision/export snapshots from overwriting one another and never runs
    /// disk or CryptoKit work on the MainActor.
}

/// The process-wide clear epoch is a legacy counter kept for callers that do not hold a
/// cache instance. New code captures `CampusCache.State` and passes it to
/// `write(_:expected:)`, which is checked inside the actor.
nonisolated final class CampusCacheGenerationBox: Sendable {
    private let value = Mutex<UInt64>(0)

    var current: Int {
        Int(value.withLock { $0 })
    }

    @discardableResult
    func advance() -> UInt64 {
        value.withLock { current in
            current += 1
            return current
        }
    }
}

/// A nonisolated value type gives the actor a separate isolation domain even
/// under SWIFT_DEFAULT_ACTOR_ISOLATION=MainActor. The vault's CryptoKit work and
/// directory traversal therefore stay off the UI actor.
nonisolated struct CampusCacheStorage: Sendable {
    private static let maximumEntryBytes = 8 * 1024 * 1024

    /// One cached response. `modifiedAt` is the version: the newest entry wins when two
    /// devices merge. Equal timestamps are broken by the content digest, deterministically,
    /// so both devices keep the same bytes. The digest only settles ties; it is not an order.
    struct Export: Codable, Equatable, Sendable {
        struct Entry: Codable, Equatable, Sendable {
            let data: Data
            let modifiedAt: Date
            let checksum: String

            init(data: Data, modifiedAt: Date) {
                self.data = data
                self.modifiedAt = modifiedAt
                self.checksum = CampusCacheStorage.digest(data)
            }

            static func merge(_ local: Entry, _ remote: Entry) -> Entry {
                if local.modifiedAt != remote.modifiedAt {
                    return local.modifiedAt > remote.modifiedAt ? local : remote
                }
                return local.checksum >= remote.checksum ? local : remote
            }
        }

        var entries: [String: Entry]
        var exportedAt: Date
        /// Bumped when the user clears *all* synced caches. Entries from a lower epoch belong to
        /// a generation the user deleted, so they are dropped on merge instead of being restored
        /// by a device that was offline at the time. A cloud-side counter is what makes the
        /// deletion stick across devices whose clocks disagree.
        var epoch: UInt64

        /// Older cloud records stored a bare `[path: plaintext]` map without per-entry dates.
        /// Those cannot be dated reliably, so they decode with a distant-past date and only ever
        /// fill entries a device is missing; they never overwrite a dated local entry.
        enum Legacy: Codable { case entries([String: Data]) }

        init(entries: [String: Entry], exportedAt: Date, epoch: UInt64 = 0) {
            self.entries = entries
            self.exportedAt = exportedAt
            self.epoch = epoch
        }

        /// Older cloud records stored `entries` as a bare `[path: plaintext]` map without
        /// per-entry dates. Those cannot be dated reliably, so each legacy entry decodes with a
        /// distant-past date: it only ever fills an entry a device is missing and never
        /// overwrites a dated one.
        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let exportedAt = try container.decode(Date.self, forKey: .exportedAt)
            let epoch = try container.decodeIfPresent(UInt64.self, forKey: .epoch) ?? 0
            if let dated = try? container.decode([String: Entry].self, forKey: .entries) {
                self.init(entries: dated, exportedAt: exportedAt, epoch: epoch)
                return
            }
            let legacy = try container.decode([String: Data].self, forKey: .entries)
            self.init(entries: legacy.mapValues { Entry(data: $0, modifiedAt: .distantPast) },
                      exportedAt: exportedAt, epoch: epoch)
        }

        /// Merges two exports. A higher epoch means the user cleared all synced caches after the
        /// other side's data was written, so that older generation is discarded wholesale rather
        /// than compared by date. Within one epoch the newest entry per path wins, so the result
        /// is the same regardless of which device syncs first.
        func merging(_ other: Export) -> Export {
            let epoch = max(self.epoch, other.epoch)
            let exportedAt = max(self.exportedAt, other.exportedAt)
            // A generation the user deleted is not merged back in, however new its timestamps look.
            guard epoch == other.epoch else { return Export(entries: entries, exportedAt: exportedAt, epoch: epoch) }
            guard epoch == self.epoch else { return Export(entries: other.entries, exportedAt: exportedAt, epoch: epoch) }
            var merged = entries
            for (path, entry) in other.entries {
                merged[path] = merged[path].map { Entry.merge($0, entry) } ?? entry
            }
            return Export(entries: merged, exportedAt: exportedAt, epoch: epoch)
        }
    }

    let studentID: String
    let root: URL

    /// Incremented only after a successful disk mutation. Failed best-effort
    /// writes do not invalidate a still-valid export.
    private var revision: UInt64 = 0
    private var clearGeneration: UInt64 = 0
    private var cachedExport: CampusCache.Export?
    private var cachedExportRevision: UInt64?
    /// Canonical query bytes key the SHA256 cache. Encoding each generic query
    /// once per call is necessary to distinguish different values of the same
    /// type; the resulting SHA256 is reused across read/write/date calls.
    private var queryDigests: [Data: String] = [:]
    private let accountDirectoryDigest: String

    init(studentID: String, root: URL) {
        self.studentID = studentID
        self.root = root
        self.accountDirectoryDigest = Self.digest(Data(studentID.utf8))
    }

    mutating func state() -> CampusCache.State {
        .init(revision: revision, generation: clearGeneration)
    }

    func fileSummary() -> (latest: Date?, bytes: Int64)? {
        guard !Task.isCancelled else { return nil }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        guard let files = FileManager.default.enumerator(
            at: accountDirectory, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles
        ) else { return nil }

        var bytes: Int64 = 0
        var latest: Date?
        for case let file as URL in files {
            guard !Task.isCancelled else { return nil }
            guard file.pathExtension == "cache",
                  let values = try? file.resourceValues(forKeys: keys),
                  values.isRegularFile == true else { continue }
            bytes += Int64(values.fileSize ?? 0)
            latest = max(latest ?? .distantPast, values.contentModificationDate ?? .distantPast)
        }
        return (latest, bytes)
    }

    private var metadataURL: URL { accountDirectory.appending(path: ".cache-sync-state") }

    func syncMetadata() throws -> CampusCache.SyncMetadata {
        do {
            return try JSONDecoder().decode(CampusCache.SyncMetadata.self, from: Data(contentsOf: metadataURL))
        } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
            error.code == CocoaError.fileReadNoSuchFile.rawValue {
            // Migrate the two marker files used by earlier installs.
            let epoch = (try? String(contentsOf: accountDirectory.appending(path: ".cache-epoch"), encoding: .utf8))
                .flatMap(UInt64.init) ?? 0
            let clearedAt = (try? String(contentsOf: accountDirectory.appending(path: ".cleared-at"), encoding: .utf8))
                .flatMap(Double.init).map(Date.init(timeIntervalSinceReferenceDate:))
            return .init(epoch: epoch, clearedAt: clearedAt)
        }
    }

    private func saveMetadata(_ metadata: CampusCache.SyncMetadata) throws {
        try FileManager.default.createDirectory(at: accountDirectory, withIntermediateDirectories: true)
        try JSONEncoder().encode(metadata).write(to: metadataURL, options: .atomic)
    }

    mutating func clear(allSynced: Bool = false) throws {
        var metadata = try syncMetadata()
        metadata.clearedAt = .now
        if allSynced { metadata.pendingClear = UUID() }
        try publish(metadata, replacingAll: true, entries: [:])
    }

    /// Prepare a complete sibling directory before publishing it. On APFS a swap
    /// commits the epoch, clear acknowledgement and all entries in one operation.
    private mutating func publish(_ metadata: CampusCache.SyncMetadata, replacingAll: Bool,
                                  entries: [String: Export.Entry]) throws {
        let manager = FileManager.default
        let directory = accountDirectory
        let staged = root.appending(path: "." + UUID().uuidString, directoryHint: .isDirectory)
        let exists = manager.fileExists(atPath: directory.path)
        defer { try? manager.removeItem(at: staged) }
        if exists && !replacingAll {
            try manager.copyItem(at: directory, to: staged)
        } else {
            try manager.createDirectory(at: staged, withIntermediateDirectories: true)
        }
        try JSONEncoder().encode(metadata).write(to: staged.appending(path: metadataURL.lastPathComponent))
        for (relative, incoming) in entries {
            try Task.checkCancellation()
            let file = staged.appending(path: relative)
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let ciphertext = try AccountDataVault.seal(incoming.data, authenticating: identity(for: file))
            try ciphertext.write(to: file)
            try manager.setAttributes([.modificationDate: incoming.modifiedAt], ofItemAtPath: file.path)
        }
        try Task.checkCancellation()
        guard renamex_np(staged.path, directory.path, UInt32(exists ? RENAME_SWAP : RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        if replacingAll {
            clearGeneration &+= 1
            queryDigests.removeAll()
        }
        invalidateExport()
    }

    private mutating func invalidateExport() {
        revision &+= 1
        cachedExport = nil
        cachedExportRevision = nil
    }

    mutating func restoreFromCloud() throws {
        var metadata = try syncMetadata()
        metadata.clearedAt = nil
        try saveMetadata(metadata)
        invalidateExport()
    }

    private static let timetableNamespaces: Set<String> = [
        digest(Data("timetable.terms".utf8)), digest(Data("timetable.schedule".utf8))
    ]

    static func isTimetablePath(_ relative: String) -> Bool {
        timetableNamespaces.contains(String(relative.prefix { $0 != "/" }))
    }

    mutating func read<Value: Decodable & Sendable, Query: Encodable & Sendable>(
        _ type: Value.Type, key: String, query: Query
    ) -> Value? {
        guard let file = try? location(key: key, query: query),
              let ciphertext = try? Data(contentsOf: file),
              let data = try? AccountDataVault.open(ciphertext, authenticating: identity(for: file)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    mutating func removeChaoxingTasks() throws {
        let file = try location(key: ChaoxingTaskStore.key, query: true)
        if FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
            invalidateExport()
        }
    }

    mutating func modificationDate<Query: Encodable & Sendable>(key: String, query: Query) -> Date? {
        guard let file = try? location(key: key, query: query) else { return nil }
        return (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    mutating func exportForSync() -> Export? {
        guard !Task.isCancelled else { return nil }
        if cachedExportRevision == revision { return cachedExport }
        guard let metadata = try? syncMetadata(), metadata.pendingClear == nil else { return nil }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]
        let complete = Mutex(true)
        guard let files = FileManager.default.enumerator(
            at: accountDirectory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles],
            errorHandler: { _, _ in complete.withLock { $0 = false }; return true }
        ) else { return nil }
        var entries: [String: Export.Entry] = [:]
        for case let file as URL in files {
            guard !Task.isCancelled else { return nil }
            guard files.level == 2, file.pathExtension == "cache" else { continue }
            let relative = file.deletingLastPathComponent().lastPathComponent + "/" + file.lastPathComponent
            guard !Self.isTimetablePath(relative) else { continue }
            guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true,
                  let date = values.contentModificationDate,
                  let ciphertext = try? Data(contentsOf: file),
                  let plaintext = try? AccountDataVault.open(ciphertext, authenticating: identity(for: file)) else {
                complete.withLock { $0 = false }
                continue
            }
            entries[relative] = Export.Entry(data: plaintext, modifiedAt: date)
        }
        guard !Task.isCancelled else { return nil }
        // Even an empty export must propagate a synced clear. A partial scan can
        // contribute readable entries, but must be retried after unlock or I/O errors.
        let result = entries.isEmpty && metadata.epoch == 0 ? nil :
            Export(entries: entries, exportedAt: .now, epoch: metadata.epoch)
        if complete.withLock({ $0 }) {
            cachedExport = result
            cachedExportRevision = revision
        }
        return result
    }

    /// Merges a cloud export into this device. Each path keeps whichever version is newer, so
    /// a device with stale data is updated instead of being skipped because the file exists.
    @discardableResult
    mutating func importFromSync(_ export: Export, acknowledgedClear: UUID?) throws -> Bool {
        var metadata = try syncMetadata()
        guard export.epoch >= metadata.epoch else { return false }
        if let pending = metadata.pendingClear, pending != acknowledgedClear { return false }

        let replacingAll = export.epoch > metadata.epoch
        var changes: [String: Export.Entry] = [:]
        for (relative, incoming) in export.entries {
            try Task.checkCancellation()
            let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") }),
                  relative.hasSuffix(".cache"), !relative.contains(".."), !relative.utf8.contains(0),
                  !Self.isTimetablePath(relative), incoming.data.count <= Self.maximumEntryBytes else { continue }
            if let clearedAt = metadata.clearedAt, incoming.modifiedAt <= clearedAt { continue }
            if !replacingAll, try keepsLocalEntry(at: accountDirectory.appending(path: relative),
                                                   known: cachedExport?.entries[relative], incoming: incoming) { continue }
            changes[relative] = incoming
        }
        guard replacingAll || metadata.pendingClear != nil || !changes.isEmpty else { return false }
        metadata.epoch = export.epoch
        metadata.pendingClear = nil
        try publish(metadata, replacingAll: replacingAll, entries: changes)
        return true
    }

    /// The file date is its sync version. Publish bytes and version in one rename
    /// so a failed timestamp update never leaves a new file with the wrong version.
    private static func commit(_ data: Data, to file: URL, modifiedAt: Date?) throws {
        guard let modifiedAt else { return try data.write(to: file, options: .atomic) }
        let staged = file.deletingLastPathComponent().appendingPathComponent("." + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: staged) }
        try data.write(to: staged, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: staged.path)
        guard rename(staged.path, file.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// A locked or unreadable file still has a sync version. Never treat an I/O
    /// error as a missing entry and overwrite a newer copy with stale cloud data.
    private mutating func keepsLocalEntry(at file: URL, known: Export.Entry?, incoming: Export.Entry) throws -> Bool {
        let date: Date
        do {
            let values = try file.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard values.isRegularFile == true, let modified = values.contentModificationDate else {
                throw CocoaError(.fileReadUnknown)
            }
            date = modified
        } catch CocoaError.fileReadNoSuchFile {
            if known != nil { invalidateExport() }
            return false
        }
        if let known, known.modifiedAt != date { invalidateExport() }
        if date != incoming.modifiedAt { return date > incoming.modifiedAt }
        // A sync pass usually just exported this entry. Only a timestamp tie
        // without verified bytes requires another decrypt and checksum.
        if let known, known.modifiedAt == date { return known.checksum >= incoming.checksum }
        let ciphertext = try Data(contentsOf: file)
        let plaintext = try AccountDataVault.open(ciphertext, authenticating: identity(for: file))
        return Self.digest(plaintext) >= incoming.checksum
    }

    @discardableResult
    mutating func write<Value: Encodable & Sendable, Query: Encodable & Sendable>(
        _ value: Value, key: String, query: Query, modifiedAt: Date? = nil, expected: CampusCache.State? = nil
    ) -> Bool {
        // Refuse a result fetched before a clear. Checked here, inside the actor's mutating
        // section, so no clear can slip between the check and the write.
        if let expected, expected.generation != clearGeneration { return false }
        do {
            let plaintext = try JSONEncoder().encode(value)
            guard plaintext.count <= Self.maximumEntryBytes else { return false }
            guard !Task.isCancelled else { return false }
            let file = try location(key: key, query: query)
            let directory = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var cacheRoot = root
            var attributes = URLResourceValues()
            attributes.isExcludedFromBackup = true
            try? cacheRoot.setResourceValues(attributes)
            let ciphertext = try AccountDataVault.seal(plaintext, authenticating: identity(for: file))
            try Self.commit(ciphertext, to: file, modifiedAt: modifiedAt)
            _ = prune(directory, keeping: file)
            invalidateExport()
            return true
        } catch {
            // Cache writes are best effort. The caller can still display the fetched result.
            return false
        }
    }

    mutating func location<Query: Encodable & Sendable>(key: String, query: Query) throws -> URL {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let queryDigest = try queryPathDigest(query, encoder: encoder)
        return accountDirectory
            .appending(path: digest(Data(key.utf8)), directoryHint: .isDirectory)
            .appending(path: queryDigest).appendingPathExtension("cache")
    }

    /// The query's canonical JSON is its cache-path identity. Different values
    /// of the same generic type must always produce different paths.
    private mutating func queryPathDigest<Query: Encodable & Sendable>(
        _ query: Query, encoder: JSONEncoder
    ) throws -> String {
        let canonical = try encoder.encode(query)
        if let cached = queryDigests[canonical] { return cached }
        let result = digest(canonical)
        // Long-running sessions see arbitrary queries. Bound both the memo count
        // and individual keys while keeping the canonical path independent of it.
        guard canonical.count <= 1_024 else { return result }
        if queryDigests.count >= 256 { queryDigests.removeAll(keepingCapacity: true) }
        queryDigests[canonical] = result
        return result
    }

    private var accountDirectory: URL {
        root.appending(path: accountDirectoryDigest, directoryHint: .isDirectory)
    }

    private func identity(for file: URL) -> Data {
        let namespace = file.deletingLastPathComponent().lastPathComponent
        return Data("campus-cache-v1:\(studentID):\(namespace):\(file.lastPathComponent)".utf8)
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func digest(_ data: Data) -> String {
        Self.digest(data)
    }

    @discardableResult
    private func prune(_ directory: URL, keeping current: URL) -> Bool {
        let key = URLResourceKey.contentModificationDateKey
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [key], options: .skipsHiddenFiles
        ) else { return false }
        let olderFiles = files.filter { $0 != current && $0.pathExtension == "cache" }
            .map { ($0, (try? $0.resourceValues(forKeys: [key]).contentModificationDate) ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
        var removed = false
        for (file, _) in olderFiles.dropFirst(23) {
            if (try? FileManager.default.removeItem(at: file)) != nil { removed = true }
        }
        return removed
    }
}
