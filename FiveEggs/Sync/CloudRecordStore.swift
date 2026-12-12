import CloudKit
import Foundation
import OSLog

@MainActor
protocol CloudRecordStore {
    func exchange<Value: Codable & Equatable & Sendable>(
        _ type: Value.Type, id name: String, merge: (Value?) async throws -> Value?
    ) async throws -> Value?
}

struct CloudKitRecordStore: CloudRecordStore {
    let database: CKDatabase
    let checkActive: () throws -> Void
    private let logger = Logger(subsystem: "top.listfx.FiveEggs", category: "CloudSync")

    func exchange<Value: Codable & Equatable & Sendable>(
        _ type: Value.Type,
        id name: String,
        merge: (Value?) async throws -> Value?
    ) async throws -> Value? {
        try checkActive()
        let id = CKRecord.ID(recordName: name)

        for attempt in 0..<3 {
            let existing: CKRecord?
            do {
                existing = try await database.record(for: id)
            } catch let error as CKError where error.code == .unknownItem {
                existing = nil
            } catch {
                logger.error("CloudKit record fetch failed")
                throw error
            }
            try checkActive()
            let cloud: Value?
            if let existing {
                guard let asset = existing["payload"] as? CKAsset, let url = asset.fileURL else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                cloud = try await CloudPayloadCrypto.decode(type, from: url)
            } else {
                cloud = nil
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
                if let saved = result.saveResults[id] {
                    _ = try saved.get()
                } else {
                    throw CKError(.internalError)
                }
                try checkActive()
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
