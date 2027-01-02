import CloudKit
import Foundation
import OSLog

@MainActor
protocol CloudRecordStore {
    func exchange<Value: Codable & Equatable & Sendable>(
        _ type: Value.Type, id name: String, merge: (Value?) async throws -> Value?
    ) async throws -> Value?
}

/// Keep one immutable snapshot per record. Never retain a mutable CKRecord or an
/// asset URL. A tag and its decoded value are published together on the main actor.
@MainActor
final class CloudRecordCache {
    private struct Snapshot {
        let owner: String
        let tag: String
        let value: any Sendable
    }
    private var records: [String: Snapshot] = [:]

    func contains(_ name: String, owner: String) -> Bool {
        records[name]?.owner == owner
    }

    func value<Value>(_ type: Value.Type, name: String, owner: String, tag: String?) -> Value? {
        guard let snapshot = records[name], snapshot.owner == owner, snapshot.tag == tag else { return nil }
        return snapshot.value as? Value
    }

    func update(_ value: any Sendable, name: String, owner: String, tag: String?) {
        records[name] = tag.map { Snapshot(owner: owner, tag: $0, value: value) }
    }

    func remove(_ name: String) { records[name] = nil }
}

final class CloudKitRecordStore: CloudRecordStore {
    // This store lives for one synchronization pass. Consume metadata once so
    // subsequent exchanges and conflict retries always see fresh server state.
    private var metadata: [CKRecord.ID: Result<CKRecord, Error>] = [:]

    init(database: CKDatabase, owner: String, cache: CloudRecordCache, checkActive: @escaping () throws -> Void) {
        self.database = database
        self.owner = owner
        self.cache = cache
        self.checkActive = checkActive
    }

    func prefetchMetadata(_ names: [String]) async throws {
        let ids = names.filter { cache.contains($0, owner: owner) }.map { CKRecord.ID(recordName: $0) }
        guard ids.count > 1 else { return }
        try checkActive()
        metadata = try await database.records(for: ids, desiredKeys: [])
        try checkActive()
    }

    let database: CKDatabase
    let owner: String
    let cache: CloudRecordCache
    let checkActive: () throws -> Void
    private let logger = Logger(subsystem: "top.listfx.FiveEggs", category: "CloudSync")

    func exchange<Value: Codable & Equatable & Sendable>(
        _ type: Value.Type,
        id name: String,
        merge: (Value?) async throws -> Value?
    ) async throws -> Value? {
        let id = CKRecord.ID(recordName: name)

        for attempt in 0..<3 {
            // A conflict can arrive after the user switched accounts or disabled sync.
            try checkActive()
            var existing: CKRecord?
            var cloud: Value?
            do {
                // Read the server tag without downloading the asset on every poll.
                // A conflict always retries from a full, current server snapshot.
                if attempt == 0, cache.contains(name, owner: owner) {
                    let metadata: CKRecord
                    if let result = self.metadata.removeValue(forKey: id) {
                        metadata = try result.get()
                    } else {
                        let results = try await database.records(for: [id], desiredKeys: [])
                        try checkActive()
                        guard let result = results[id] else { throw CKError(.internalError) }
                        metadata = try result.get()
                    }
                    cloud = cache.value(type, name: name, owner: owner, tag: metadata.recordChangeTag)
                    existing = metadata
                }
                if cloud == nil {
                    let record = try await database.record(for: id)
                    try checkActive()
                    guard let asset = record["payload"] as? CKAsset, let url = asset.fileURL else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    let decoded = try await CloudPayloadCrypto.decode(type, from: url)
                    try checkActive()
                    cache.update(decoded, name: name, owner: owner, tag: record.recordChangeTag)
                    existing = record
                    cloud = decoded
                }
            } catch let error as CKError where error.code == .unknownItem {
                try checkActive()
                cache.remove(name)
                existing = nil
                cloud = nil
            } catch {
                logger.error("CloudKit record fetch failed")
                throw error
            }
            try checkActive()
            let merged = try await merge(cloud)
            try checkActive()
            guard let merged, merged != cloud else { return merged }

            // CloudKit encrypts assets in the private database.
            let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: file) }
            try await CloudPayloadCrypto.encode(merged, to: file)
            // Sync may have been switched off, the session replaced, or the request superseded
            // while the file was written. An upload already committed cannot be undone.
            try checkActive()
            let record = existing ?? CKRecord(recordType: "FiveEggsSync", recordID: id)
            record["payload"] = CKAsset(fileURL: file)
            do {
                let result = try await database.modifyRecords(saving: [record], deleting: [],
                                                              savePolicy: .ifServerRecordUnchanged, atomically: true)
                guard let saved = result.saveResults[id] else { throw CKError(.internalError) }
                let committed = try saved.get()
                try checkActive()
                cache.update(merged, name: name, owner: owner, tag: committed.recordChangeTag)
                return merged
            } catch let error as CKError where attempt < 2 && (
                error.code == .serverRecordChanged ||
                (error.partialErrorsByItemID?[id] as? CKError)?.code == .serverRecordChanged
            ) {
                continue
            } catch {
                logger.error("CloudKit record save failed")
                throw error
            }
        }
        throw CKError(.serverRecordChanged)
    }
}
