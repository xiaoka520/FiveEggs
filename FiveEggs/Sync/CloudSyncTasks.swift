import CryptoKit
import Foundation
import WUSTFoundation

struct CloudSyncTasks {
    let store: any CloudRecordStore
    let checkActive: () throws -> Void

    func syncAccount(_ localAccount: CloudAccount?) async throws -> CloudAccount? {
        let account = try await store.exchange(CloudAccount.self, id: "recent-account-v1") { cloud async -> CloudAccount? in
            guard let localAccount else { return cloud }
            guard let cloud, cloud.lastLoginAt >= localAccount.lastLoginAt else { return localAccount }
            return cloud
        }

        try checkActive()
        return account
    }

    func syncPreferences(legacy: CloudTimetable.Version<CloudPreferences>?,
                         read: () -> CloudPreferences.Fields = CloudPreferences.localFields,
                         apply: (CloudPreferences.Fields) -> Void = CloudPreferences.apply) async throws {
        let preferences = try await store.exchange(CloudPreferences.Fields.self, id: "preferences-v1") { cloud in
            read().merging(cloud ?? .init(legacy: legacy))
        }
        try checkActive()
        if let preferences { apply(preferences) }
    }
}

// The deployed format stores laundry alongside the timetable in the same versioned record.
struct CloudLaundrySync {
    let key: SymmetricKey
    let snapshot: () -> (LaundryCredential?, Date, Data?, Date)
    let applyPreferences: (Data, Date) -> Void
    let applyCredential: (LaundryCredential?, Date) async throws -> Void

    func read() async -> CloudTimetable.Version<CloudLaundry>? {
        let (credential, modifiedAt, preferences, date) = snapshot()
        return await CloudPayloadCrypto.localLaundry(credential, credentialModifiedAt: modifiedAt,
            preferences: preferences, preferencesModifiedAt: date, key: key)
    }

    func apply(_ cloud: CloudLaundry, checkActive: () throws -> Void) async throws {
        let result = await CloudPayloadCrypto.openLaundry(cloud, key: key)
        try checkActive()
        if let data = result.preferences { applyPreferences(data, cloud.preferencesModifiedAt) }
        if cloud.signedOut == true {
            try await applyCredential(nil, cloud.credentialModifiedAt)
        } else if let credential = result.credential {
            try await applyCredential(credential, cloud.credentialModifiedAt)
        }
    }
}

extension CloudLaundrySync {
    init(session: LaundrySession, key: SymmetricKey) {
        self.init(key: key, snapshot: {
            (session.credential, session.credentialModifiedAt,
             UserDefaults.standard.data(forKey: "laundryPreferences.v1"),
             UserDefaults.standard.object(forKey: CloudLaundry.preferencesDateKey) as? Date ?? .distantPast)
        }, applyPreferences: LaundryPreferences.shared.applyCloud, applyCredential: session.applyCloudCredential)
    }
}

struct CloudTimetableSync {
    let store: any CloudRecordStore
    let context: CloudSync.SyncContext
    let checkActive: () throws -> Void

    func synchronize(recordName: String, timetable: TimetableModel, cache: CampusCache?,
                     laundry: CloudLaundrySync? = nil) async throws -> CloudTimetable? {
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
            if context.options.laundryAccount { local.laundry = await laundry?.read() }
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
            try checkActive()
            if context.options.laundryAccount, let laundry, let cloud = merged.laundry?.value {
                try await laundry.apply(cloud, checkActive: checkActive)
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
