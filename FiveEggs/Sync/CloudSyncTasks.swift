import CryptoKit
import Foundation
import WUSTFoundation

struct CloudSyncTasks {
    static let accountID = "recent-account-v1"
    static let preferencesID = "preferences-v1"
    static func examsID(_ recordName: String) -> String { recordName + "-custom-exams-v1" }

    let store: any CloudRecordStore
    let checkActive: () throws -> Void

    func syncAccount(_ localAccount: CloudAccount?) async throws -> CloudAccount? {
        let account = try await store.exchange(CloudAccount.self, id: Self.accountID) { cloud async -> CloudAccount? in
            guard let localAccount else { return cloud }
            guard let cloud, cloud.lastLoginAt >= localAccount.lastLoginAt else { return localAccount }
            return cloud
        }

        try checkActive()
        return account
    }

    // Separate record so older clients and cache clears cannot discard exam edits.
    func syncCustomExams(_ exams: CustomExamStore, recordName: String) async throws {
        try checkActive()
        let merged = try await store.exchange(CustomExamStore.Snapshot.self, id: Self.examsID(recordName)) { cloud in
            let result = try exams.merging(cloud ?? [:])
            return result.isEmpty ? nil : result
        }
        try checkActive()
        if let merged { try exams.apply(merged) }
    }

    // Only the second meter is synced. A dated nil represents an explicit removal.
    func syncCampusMeter(_ session: CampusCardSession, studentID: String, recordName: String) async throws {
        try checkActive()
        guard !studentID.isEmpty, session.studentID == studentID, !session.closed, session.syncEnabled else { return }
        let item = CampusMeterPreferences.item(for: studentID)
        guard let data = try item.read() else { return }
        var local = try JSONDecoder().decode(CampusMeterPreferences.self, from: data)
        let cardAccount = local.account
        func stillActive() -> Bool {
            !session.closed && session.syncEnabled && (!session.signedIn || session.account == cardAccount)
        }
        guard stillActive() else { return }
        let account = CloudPayloadCrypto.recordName(studentID: cardAccount)
        let id = recordName + "-manual-meter-v1-" + account
        typealias Meter = CampusMeterPreferences.ManualMeter
        let current = local.manualMeter
        let merged = try await store.exchange(Meter.self, id: id) { remote in
            try checkActive()
            guard stillActive(), try item.read() == data else { throw CancellationError() }
            return Meter.latest(current, remote)
        }
        try checkActive()
        guard let merged, merged != current, stillActive(),
              !session.loading, !session.restoring, try item.read() == data else { return }
        local.additional = merged.value
        local.additionalModifiedAt = merged.modifiedAt
        try item.write(JSONEncoder().encode(local))
        session.receivedMeters(local)
    }

    func syncPreferences(legacy: CloudTimetable.Version<CloudPreferences>?,
                         read: () -> CloudPreferences.Fields = CloudPreferences.localFields,
                         apply: (CloudPreferences.Fields) -> Void = CloudPreferences.apply) async throws {
        let preferences = try await store.exchange(CloudPreferences.Fields.self, id: Self.preferencesID) { cloud in
            read().merging(cloud ?? .init(legacy: legacy))
        }
        try checkActive()
        if let preferences { apply(preferences) }
    }

    func syncLaundry(_ laundry: LaundrySession, legacy: CloudTimetable.Version<CloudLaundry>?,
                     owner: String, recordName: String) async throws {
        try checkActive()
        guard !laundry.closed, laundry.storage.recordName == recordName else { throw CancellationError() }
        let local = LaundrySnapshot(credential: laundry.credential, modifiedAt: laundry.credentialModifiedAt,
                                    preferences: laundry.preferences.snapshot,
                                    preferencesDate: laundry.preferences.modifiedAt)
        // A pending Pangguai key must not prevent a UJing sign-out from propagating.
        var waitingForKey = false
        do {
            try await syncLaundry(local, legacy: legacy, owner: owner, recordName: recordName,
                                  applyPreferences: laundry.preferences.applyCloud,
                                  applyCredential: laundry.applyCloudCredential)
        } catch is CloudLaundryKeyStore.KeyUnavailable {
            waitingForKey = true
        }
        try checkActive()
        guard !laundry.closed else { throw CancellationError() }
        let ujing = DeviceSnapshot(credential: laundry.ujingCredential, modifiedAt: laundry.ujingModifiedAt,
                                   preferences: laundry.ujingPreferences.snapshot,
                                   preferencesDate: laundry.ujingPreferences.modifiedAt)
        try await LaundryDiagnostics.ujingRequest("cloudSync") {
            try await syncLaundry(ujing, legacy: nil, owner: owner, recordName: recordName,
                                  applyPreferences: laundry.ujingPreferences.applyCloud, applyCredential: laundry.applyCloudUJing)
        }
        if waitingForKey { throw CloudLaundryKeyStore.KeyUnavailable() }
    }

    typealias LaundrySnapshot = DeviceSnapshot<LaundryCredential>

    struct DeviceSnapshot<C: CloudDeviceCredential> {
        let credential: C?
        let modifiedAt: Date
        let preferences: Data?
        let preferencesDate: Date
    }

    func syncLaundry<C: CloudDeviceCredential>(_ snapshot: DeviceSnapshot<C>, legacy: CloudTimetable.Version<CloudLaundry>?,
                     owner: String, recordName: String,
                     applyPreferences: ((Data, Date) -> Void)?,
                     applyCredential: (C?, Date) async throws -> Void) async throws {
        typealias Version = CloudTimetable.Version<CloudLaundry>
        // A separate record keeps older clients from overwriting the new credential format.
        let synced = try await store.exchange(Version.self, id: recordName + C.recordSuffix) { remote -> Version? in
            let key: (id: UUID, key: SymmetricKey)?
            if let remote, remote.value.encryptedCredential != nil {
                guard let id = remote.value.credentialKeyID else { throw CocoaError(.fileReadCorruptFile) }
                key = (id, try CloudLaundryKeyStore.load(owner: owner, id: id))
            } else if snapshot.credential != nil || (remote == nil && legacy?.value.encryptedCredential != nil) {
                key = try CloudLaundryKeyStore.create(owner: owner)
            } else {
                key = nil
            }
            let local = try await CloudPayloadCrypto.localLaundry(
                snapshot.credential, credentialModifiedAt: snapshot.modifiedAt, preferences: snapshot.preferences,
                preferencesModifiedAt: snapshot.preferencesDate, key: key?.key, keyID: key?.id
            )
            if let remote { return CloudLaundry.merge(local, remote) }
            if let legacy, legacy.value.encryptedCredential != nil, let key {
                let migrated = try await CloudPayloadCrypto.migrateLaundry(legacy, owner: owner, key: key.key, keyID: key.id)
                return CloudLaundry.merge(local, migrated)
            }
            return CloudLaundry.merge(local, legacy)
        }
        try checkActive()
        guard let cloud = synced?.value else { return }
        let incoming: C?
        if cloud.encryptedCredential != nil {
            guard let id = cloud.credentialKeyID else { throw CocoaError(.fileReadCorruptFile) }
            let key = try CloudLaundryKeyStore.load(owner: owner, id: id)
            incoming = try await CloudPayloadCrypto.openLaundry(cloud, key: key, as: C.self)
        } else {
            incoming = nil
        }
        try checkActive()
        if let data = cloud.preferences {
            applyPreferences?(data, cloud.preferencesModifiedAt)
        }
        if cloud.signedOut == true {
            try await applyCredential(nil, cloud.credentialModifiedAt)
        } else if let incoming {
            try await applyCredential(incoming, cloud.credentialModifiedAt)
        }
        try checkActive()
        // Only remove the old copy once the secure record exists. Retry cleanup after interruptions.
        if let legacy {
            _ = try await store.exchange(CloudTimetable.self, id: recordName) { remote in
                guard var remote, remote.laundry == legacy else { return remote }
                remote.laundry = nil
                return remote
            }
        }
    }
}

struct CloudTimetableSync {
    let store: any CloudRecordStore
    let context: CloudSync.SyncContext
    let checkActive: () throws -> Void

    func synchronize(recordName: String, timetable: TimetableModel, cache: CampusCache?) async throws -> CloudTimetable? {
        let metadata: CampusCache.SyncMetadata?
        if let cache, let expected = context.cacheState {
            metadata = try await cache.syncMetadata(expected: expected)
        } else {
            metadata = nil
        }
        let localEpoch = metadata?.epoch ?? 0
        let pendingClear = metadata?.pendingClear
        let syncCourses = context.options.customCourses ?? context.options.timetable
        let merged = try await store.exchange(CloudTimetable.self, id: recordName) { cloud async throws -> CloudTimetable? in
            guard await Self.isCacheCurrent(cache, token: context.cacheState) else { throw CancellationError() }
            var remote = cloud ?? CloudTimetable()
            remote.removeLegacyTimetableCacheEntries()
            var local = CloudTimetable()
            if context.options.timetable, pendingClear == nil, localEpoch >= remote.cacheEpoch {
                local = await timetable.cloudSnapshot()
            }
            local.customCourses = syncCourses ? timetable.legacyCourseSnapshot() : [:]
            local.courseEntries = syncCourses ? timetable.customCourseSnapshot() : nil
            if context.options.caches, pendingClear == nil, let cache, localEpoch >= remote.cacheEpoch {
                local.caches = await Self.localCaches(cache)
            }

            if localEpoch > remote.cacheEpoch {
                // A clear made by a previous app version may already have a local epoch.
                remote.terms = nil
                remote.schedules = [:]
                remote.caches = .init(value: .init(entries: [:], exportedAt: .distantPast, epoch: localEpoch),
                                      modifiedAt: .distantPast)
            }

            var result = local.merging(cloud: remote)
            if let pendingClear { try result.applyCacheClear(pendingClear, localEpoch: localEpoch) }
            guard await Self.isCacheCurrent(cache, token: context.cacheState) else { throw CancellationError() }
            return result.isEmpty ? nil : result
        }
        try checkActive()
        guard await Self.isCacheCurrent(cache, token: context.cacheState) else { throw CancellationError() }
        try checkActive()
        if let merged {
            var applyToken = context.cacheState
            if let cache, let expected = applyToken, var export = merged.caches?.value {
                if !context.options.caches { export.entries = [:] }
                let acknowledged = pendingClear.flatMap {
                    merged.acknowledgedCacheClears?.contains($0) == true ? $0 : nil
                }
                applyToken = try await cache.importFromSync(export, expected: expected, acknowledgedClear: acknowledged)
            }
            try checkActive()
            if let applyToken, applyToken.generation != context.cacheState?.generation {
                try await timetable.reloadClearedCache(expected: applyToken, checkActive: checkActive)
            }
            try checkActive()
            if syncCourses { try timetable.applyCustomCourseSnapshot(merged) }
            if let applyToken, context.options.timetable {
                try await timetable.applyCloudSnapshot(merged, expected: applyToken, checkActive: checkActive)
            }
        }
        return merged
    }

    /// True while the cache has not been cleared since the pass started. Read on the cache
    /// actor so the answer is consistent with what a subsequent write or import will see.
    private static func isCacheCurrent(_ cache: CampusCache?, token: CampusCache.State?) async -> Bool {
        guard let cache else { return true }
        guard let token else { return false }
        return await cache.state().generation == token.generation
    }

    /// 工具页缓存：整包按相对路径迁移，不依赖各页的具体类型；对端用本机密钥重新加密落盘。
    private static func localCaches(_ cache: CampusCache) async -> CloudTimetable.Version<CampusCache.Export>? {
        guard let export = await cache.exportForSync() else { return nil }
        return .init(value: export, modifiedAt: export.exportedAt)
    }
}
