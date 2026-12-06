import CryptoKit
import Foundation
import Synchronization

/// The account-local facade. It is safe to retain from the MainActor; all expensive
/// work runs on `storage` and never hops back to the UI actor.
actor CampusCache {
    let studentID: String
    let root: URL

    static let didWrite = Notification.Name("CampusCache.didWrite")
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

    func clear() async throws {
        try Task.checkCancellation()
        try storage.clear()
        _ = Self.generationBox.advance()
        await postWriteNotification()
    }

    func read<Value: Decodable & Sendable, Query: Encodable & Sendable>(
        _ type: Value.Type, key: String, query: Query
    ) async -> Value? {
        guard !Task.isCancelled else { return nil }
        return storage.read(type, key: key, query: query)
    }

    func modificationDate<Query: Encodable & Sendable>(key: String, query: Query) async -> Date? {
        guard !Task.isCancelled else { return nil }
        return storage.modificationDate(key: key, query: query)
    }

    func latestWriteDate() async -> Date? {
        guard !Task.isCancelled else { return nil }
        return storage.latestWriteDate()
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

    /// Only fills entries missing on this device, preserving newer local data.
    func importFromSync(_ export: Export) async {
        guard !Task.isCancelled else { return }
        guard storage.importFromSync(export) else { return }
        await postWriteNotification()
    }

    func write<Value: Encodable & Sendable, Query: Encodable & Sendable>(
        _ value: Value, key: String, query: Query, modifiedAt: Date? = nil
    ) async {
        guard !Task.isCancelled else { return }
        guard storage.write(value, key: key, query: query, modifiedAt: modifiedAt) else { return }
        await postWriteNotification()
    }

    /// A snapshot of revision and clear epoch, captured without disk I/O.
    /// Use this before a long request and compare with the current value before
    /// storing the response.
    func state() async -> State {
        storage.state()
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

/// Mutex protects the one legacy process-wide counter. It is not a cache lock:
/// all account work remains serialized by the CampusCache actor.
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
    struct Export: Codable, Equatable, Sendable {
        var entries: [String: Data]
        var exportedAt: Date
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

    func latestWriteDate() -> Date? {
        guard !Task.isCancelled else { return nil }
        return scanLatestWriteDate()
    }

    private func scanLatestWriteDate() -> Date? {
        guard !Task.isCancelled else { return nil }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]
        guard let files = FileManager.default.enumerator(
            at: accountDirectory, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles
        ) else { return nil }

        var latest: Date?
        for case let file as URL in files {
            guard !Task.isCancelled else { return nil }
            guard file.pathExtension == "cache",
                  let values = try? file.resourceValues(forKeys: keys),
                  values.isRegularFile == true else { continue }
            latest = max(latest ?? .distantPast, values.contentModificationDate ?? .distantPast)
        }
        return latest
    }

    mutating func clear() throws {
        do {
            try FileManager.default.removeItem(at: accountDirectory)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // An account without a cache is already clear.
        }
        revision &+= 1
        clearGeneration &+= 1
        cachedExport = nil
        cachedExportRevision = nil
        queryDigests.removeAll()
    }

    mutating func read<Value: Decodable & Sendable, Query: Encodable & Sendable>(
        _ type: Value.Type, key: String, query: Query
    ) -> Value? {
        guard let file = try? location(key: key, query: query),
              let ciphertext = try? Data(contentsOf: file),
              let data = try? AccountDataVault.open(ciphertext, authenticating: identity(for: file)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    mutating func modificationDate<Query: Encodable & Sendable>(key: String, query: Query) -> Date? {
        guard let file = try? location(key: key, query: query) else { return nil }
        return (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    mutating func exportForSync() -> Export? {
        if let cachedExportRevision, cachedExportRevision == revision { return cachedExport }
        guard !Task.isCancelled else { return nil }
        // Cache an empty result as well. Otherwise an account with no cache would
        // walk the same directory on every 60-second sync tick.
        cachedExport = makeExport()
        cachedExportRevision = revision
        return cachedExport
    }

    private func makeExport() -> Export? {
        let keys: Set<URLResourceKey> = [.isRegularFileKey]
        guard let files = FileManager.default.enumerator(
            at: accountDirectory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
        ) else { return nil }
        var entries: [String: Data] = [:]
        for case let file as URL in files {
            guard !Task.isCancelled else { return nil }
            guard (try? file.resourceValues(forKeys: keys).isRegularFile) == true, file.pathExtension == "cache",
                  let ciphertext = try? Data(contentsOf: file),
                  let plaintext = try? AccountDataVault.open(ciphertext, authenticating: identity(for: file)) else { continue }
            let prefix = accountDirectory.path + "/"
            guard file.path.hasPrefix(prefix) else { continue }
            entries[String(file.path.dropFirst(prefix.count))] = plaintext
        }
        return entries.isEmpty ? nil : Export(entries: entries, exportedAt: .now)
    }

    @discardableResult
    mutating func importFromSync(_ export: Export) -> Bool {
        var imported = false
        for (relative, plaintext) in export.entries {
            guard !relative.contains(".."), !relative.hasPrefix("/") else { continue }
            let file = accountDirectory.appending(path: relative)
            guard !FileManager.default.fileExists(atPath: file.path) else { continue }
            guard !Task.isCancelled else { break }
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                let ciphertext = try AccountDataVault.seal(plaintext, authenticating: identity(for: file))
                try ciphertext.write(to: file, options: .atomic)
                imported = true
            } catch {
                // 迁移是尽力而为；失败的条目会由下次正常请求补上。
            }
        }
        if imported {
            revision &+= 1
            cachedExport = nil
            cachedExportRevision = nil
        }
        return imported
    }

    @discardableResult
    mutating func write<Value: Encodable & Sendable, Query: Encodable & Sendable>(
        _ value: Value, key: String, query: Query, modifiedAt: Date? = nil
    ) -> Bool {
        do {
            let plaintext = try JSONEncoder().encode(value)
            guard plaintext.count <= 8 * 1024 * 1024 else { return false }
            guard !Task.isCancelled else { return false }
            let file = try location(key: key, query: query)
            let directory = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var cacheRoot = root
            var attributes = URLResourceValues()
            attributes.isExcludedFromBackup = true
            try? cacheRoot.setResourceValues(attributes)
            let ciphertext = try AccountDataVault.seal(plaintext, authenticating: identity(for: file))
            try ciphertext.write(to: file, options: .atomic)
            if let modifiedAt {
                try FileManager.default.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: file.path)
            }
            _ = prune(directory, keeping: file)
            revision &+= 1
            cachedExport = nil
            cachedExportRevision = nil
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
