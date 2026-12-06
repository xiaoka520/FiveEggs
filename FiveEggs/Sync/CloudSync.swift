import CloudKit
import CryptoKit
import Foundation
import Observation
import OSLog
import WUSTFoundation

nonisolated struct CloudAccount: Codable, Equatable, Sendable {
    let studentID: String
    let lastLoginAt: Date
}

/// 哪些内容走 iCloud。默认全开，用户在「iCloud 同步」页按项关闭。
nonisolated struct CloudSyncOptions: Codable, Equatable, Sendable {
    var timetable = true
    var preferences = true
    var laundryAccount = true
    var caches = true

    static let storageKey = "cloudSyncOptions.v1"

    static func load() -> Self {
        UserDefaults.standard.data(forKey: storageKey)
            .flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? Self()
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}

/// 设置页里的各项配置。只放与 Apple 账户、设备无关的偏好，IPv6 这种和当前网络绑定的不进云。
nonisolated struct CloudPreferences: Codable, Equatable, Sendable {
    static let themeKey = "appTheme"
    var themeRawValue: String?
    var paletteRawValue: String?
    var campusRawValue: String?
    var currentCourseHDR: Bool?
    var autoStartLiveActivity: Bool?

    static let modifiedAtKey = "cloudPreferencesModifiedAt"

    static func current() -> Self {
        let defaults = UserDefaults.standard
        #if os(iOS)
        let autoStart = defaults.object(forKey: LaundryLiveActivities.autoStartKey) as? Bool
        #else
        let autoStart: Bool? = nil
        #endif
        return Self(
            themeRawValue: defaults.string(forKey: themeKey),
            paletteRawValue: defaults.string(forKey: AppPalette.storageKey),
            campusRawValue: defaults.string(forKey: TimetableCampus.storageKey),
            currentCourseHDR: defaults.object(forKey: TimetableWeekGrid.currentCourseHDRKey) as? Bool,
            autoStartLiveActivity: autoStart
        )
    }

    /// 把云端偏好写回本机；只覆盖云端有明确值的项。
    func apply(modifiedAt: Date) {
        let defaults = UserDefaults.standard
        if let themeRawValue { defaults.set(themeRawValue, forKey: Self.themeKey) }
        if let paletteRawValue { defaults.set(paletteRawValue, forKey: AppPalette.storageKey) }
        if let campusRawValue { defaults.set(campusRawValue, forKey: TimetableCampus.storageKey) }
        if let currentCourseHDR { defaults.set(currentCourseHDR, forKey: TimetableWeekGrid.currentCourseHDRKey) }
        #if os(iOS)
        if let autoStartLiveActivity { defaults.set(autoStartLiveActivity, forKey: LaundryLiveActivities.autoStartKey) }
        #endif
        defaults.set(modifiedAt, forKey: Self.modifiedAtKey)
    }

    static func touch() {
        UserDefaults.standard.set(Date.now, forKey: modifiedAtKey)
    }
}

/// 物联网设备账户与偏好。凭据用 CloudKit 用户记录派生的密钥加密后上云，对端拿到后再用本机密钥落盘。
nonisolated struct CloudLaundry: Codable, Equatable, Sendable {
    /// AES-GCM 密文（combined），密钥由 `CloudSync.laundryKey` 派生。
    var encryptedCredential: Data?
    var credentialModifiedAt: Date = .distantPast
    var preferences: Data?
    var preferencesModifiedAt: Date = .distantPast
}

nonisolated struct CloudTimetable: Codable, Equatable, Sendable {
    nonisolated struct Version<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
        let value: Value
        let modifiedAt: Date

        static func latest(_ local: Self?, _ cloud: Self?) -> Self? {
            guard let cloud else { return local }
            guard let local, local.modifiedAt > cloud.modifiedAt else { return cloud }
            return local
        }
    }

    nonisolated struct Schedule: Codable, Equatable, Sendable {
        let timetable: Timetable
        let calendar: TeachingCalendar?
    }

    var terms: Version<AcademicTermList>?
    var schedules: [String: Version<Schedule>] = [:]
    var customCourses: [String: Version<[CourseMeeting]>] = [:]
    // 以下三块为 v2 新增；旧记录没有这些字段，解码为 nil 即可。
    var preferences: Version<CloudPreferences>?
    var laundry: Version<CloudLaundry>?
    var caches: Version<CampusCache.Export>?

    var isEmpty: Bool {
        terms == nil && schedules.isEmpty && customCourses.isEmpty
            && preferences == nil && laundry == nil && caches == nil
    }

    func merging(cloud: Self) -> Self {
        Self(
            terms: Version.latest(terms, cloud.terms),
            schedules: schedules.merging(cloud.schedules) { Version.latest($0, $1) ?? $1 },
            customCourses: customCourses.merging(cloud.customCourses) { local, remote in
                // Older installs only stored course arrays, without an edit date.
                if local.modifiedAt == .distantPast, remote.modifiedAt == .distantPast {
                    return Version(
                        value: remote.value + local.value.filter { !remote.value.contains($0) },
                        modifiedAt: .distantPast
                    )
                }
                return Version.latest(local, remote) ?? remote
            },
            preferences: Version.latest(preferences, cloud.preferences),
            laundry: Version.latest(laundry, cloud.laundry),
            caches: caches.map { local in
                var merged = local.value.merging(cloud.caches?.value ?? CampusCache.Export(entries: [:], exportedAt: .distantPast))
                merged.exportedAt = max(local.modifiedAt, cloud.caches?.modifiedAt ?? .distantPast)
                return Version(value: merged, modifiedAt: merged.exportedAt)
            } ?? cloud.caches
        )
    }
}

/// Payload encoding and credential crypto run on their own executor, so JSON,
/// file reads and AES-GCM never inherit the caller's MainActor isolation.
actor CloudPayloadCrypto {
    nonisolated static func recordName(studentID: String) -> String {
        "timetable-v1-" + SHA256.hash(data: Data(studentID.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func laundryKey(owner: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: Data(owner.utf8)),
            info: Data("fiveeggs.cloud.laundry.v1".utf8),
            outputByteCount: 32
        )
    }

    static func decode<Value: Decodable & Sendable>(_ type: Value.Type, from url: URL) throws -> Value {
        try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }

    static func encode<Value: Encodable & Sendable>(_ value: Value, to url: URL) throws {
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }

    static func localLaundry(
        _ credential: LaundryCredential?,
        preferences: Data?,
        preferencesModifiedAt: Date,
        key: SymmetricKey
    ) -> CloudTimetable.Version<CloudLaundry>? {
        var cloud = CloudLaundry()
        if let credential, let plaintext = try? JSONEncoder().encode(credential),
           let sealed = try? AES.GCM.seal(plaintext, using: key),
           let combined = sealed.combined {
            cloud.encryptedCredential = combined
            cloud.credentialModifiedAt = credential.lastVerifiedAt
        }
        if let preferences {
            cloud.preferences = preferences
            cloud.preferencesModifiedAt = preferencesModifiedAt
        }
        return cloud.encryptedCredential == nil && cloud.preferences == nil
            ? nil : .init(value: cloud, modifiedAt: max(cloud.credentialModifiedAt, cloud.preferencesModifiedAt))
    }

    struct OpenedLaundry: Sendable {
        let credential: LaundryCredential?
        let preferences: Data?
    }

    static func openLaundry(_ cloud: CloudLaundry, key: SymmetricKey) -> OpenedLaundry {
        let credential: LaundryCredential?
        if let encrypted = cloud.encryptedCredential,
           let plaintext = try? AES.GCM.open(AES.GCM.SealedBox(combined: encrypted), using: key) {
            credential = try? JSONDecoder().decode(LaundryCredential.self, from: plaintext)
        } else {
            credential = nil
        }
        return OpenedLaundry(credential: credential, preferences: cloud.preferences)
    }
}

/// Small MainActor-owned memo. The heavy computations are performed by the
/// payload actor before entering this cache.
@MainActor
final class CloudSyncMemo<Value: Sendable> {
    private var entries: [String: Value] = [:]

    func value(for key: String) -> Value? {
        entries[key]
    }

    func cache(_ value: Value, for key: String) {
        entries[key] = value
    }
}

@Observable
final class CloudSync {
    static let enabledKey = "cloudSyncEnabled"
    private static let ownerKey = "cloudSyncAppleAccount"
    private static let containerID = "iCloud.top.listfx.FiveEggs"
    private static let recordNames = CloudSyncMemo<String>()
    private static let laundryKeys = CloudSyncMemo<SymmetricKey>()
    private let logger = Logger(subsystem: "top.listfx.FiveEggs", category: "CloudSync")

    /// 首次启动时把开关写成打开。`@AppStorage` 与 `checkActive` 都只看 `enabledKey`，这样只有一处真相。
    static func ensureDefaultEnabled() {
        guard UserDefaults.standard.object(forKey: enabledKey) == nil else { return }
        UserDefaults.standard.set(true, forKey: enabledKey)
    }

    enum Status {
        case waiting, syncing, current, unavailable, accountChanged, serverRejected, failed
    }

    private(set) var status: Status = .waiting
    private(set) var account: CloudAccount?
    private(set) var requestID = 0
    /// Identifies the campus session a pass belongs to. Opening or closing a session replaces
    /// it, so a pass that started under the previous session cannot apply anything to the new one.
    private var sessionToken = UUID()
    /// Guards against two passes overlapping on the same record when a task restart races a
    /// cancellation that has not been observed yet.
    private var isSynchronizing = false
    var options = CloudSyncOptions.load() {
        didSet { options.save(); requestID += 1 }
    }

    func requestSync() {
        requestID += 1
    }

    /// Call when the campus session is replaced or closed. Any pass still running for the
    /// previous session stops before its next check and before it uploads or applies anything.
    func sessionChanged() {
        sessionToken = UUID()
        requestID += 1
    }

    func reset() {
        account = nil
        status = .waiting
        UserDefaults.standard.removeObject(forKey: Self.ownerKey)
        // Turning sync off must stop a pass that is still running, not just bump its request.
        sessionToken = UUID()
        requestSync()
    }

    func appleAccountChanged() {
        account = nil
        status = .waiting
        requestSync()
    }

    func maintainWhileActive(
        localAccount: CloudAccount?, timetable: TimetableModel?, laundry: LaundrySession?, cache: CampusCache?
    ) async {
        while !Task.isCancelled {
            let activeRequest = requestID
            await synchronize(localAccount: localAccount, timetable: timetable, laundry: laundry, cache: cache, request: activeRequest)
            do {
                try await Task.sleep(for: .seconds(60))
            } catch {
                return
            }
        }
    }

    private func synchronize(
        localAccount: CloudAccount?, timetable: TimetableModel?, laundry: LaundrySession?, cache: CampusCache?, request: Int
    ) async {
        // Everything a pass may read is captured once here. Reading `options` or the account
        // mid-pass would mix a snapshot from before a change with one from after it.
        let context = SyncContext(requestID: request, sessionToken: sessionToken,
                                  studentID: localAccount?.studentID,
                                  options: options, cacheState: await cache?.state())
        guard !isSynchronizing else { return }
        isSynchronizing = true
        defer { isSynchronizing = false }
        status = .syncing
        var stage = "account status"
        do {
            let container = CKContainer(identifier: Self.containerID)
            let availability = try await container.accountStatus()
            try checkActive(context)
            guard availability == .available else {
                account = nil
                status = .unavailable
                return
            }

            stage = "Apple account"
            let owner = try await container.userRecordID().recordName
            try checkActive(context)
            let defaults = UserDefaults.standard
            if let previousOwner = defaults.string(forKey: Self.ownerKey), previousOwner != owner {
                account = nil
                status = .accountChanged
                return
            }
            defaults.set(owner, forKey: Self.ownerKey)
            let database = container.privateCloudDatabase

            stage = "campus account"
            account = try await exchange(CloudAccount.self, id: "recent-account-v1", database: database, context: context) { cloud async -> CloudAccount? in
                guard let localAccount else { return cloud }
                guard let cloud, cloud.lastLoginAt >= localAccount.lastLoginAt else { return localAccount }
                return cloud
            }

            if let timetable, let localAccount {
                stage = "timetable"
                let recordName = Self.recordNames.value(for: localAccount.studentID)
                    ?? CloudPayloadCrypto.recordName(studentID: localAccount.studentID)
                Self.recordNames.cache(recordName, for: localAccount.studentID)
                // 物联网设备账户凭据密钥由 Apple 账户记录 ID 派生，同一 Apple 账户的每台设备都能独立算出同一把。
                let laundryKey = Self.laundryKey(owner: owner)
                let localPreferences = context.options.preferences ? Self.localPreferences() : nil
                let merged = try await exchange(CloudTimetable.self, id: recordName, database: database, context: context) { cloud async throws -> CloudTimetable? in
                    try checkActive(context)
                    // A clear since the pass began invalidates the whole snapshot: taking it
                    // now would publish data this device no longer has.
                    guard await Self.isCacheCurrent(cache, token: context.cacheState) else { throw CancellationError() }
                    var local = CloudTimetable()
                    if context.options.timetable { local = await timetable.cloudSnapshot() }
                    local.preferences = localPreferences
                    if context.options.laundryAccount, let laundry {
                        local.laundry = await Self.localLaundry(laundry, key: laundryKey)
                    }
                    if context.options.caches, let cache { local.caches = await Self.localCaches(cache) }
                    try checkActive(context)
                    // The snapshot took time to build; if the cache changed under it, this pass
                    // must abort rather than upload a half-old result.
                    guard await Self.isCacheCurrent(cache, token: context.cacheState) else { throw CancellationError() }
                    var result = local.merging(cloud: cloud ?? CloudTimetable())
                    // 用户关掉的块：不参与合并，云端原样保留，本机也不应用。
                    if !context.options.timetable {
                        result.terms = cloud?.terms
                        result.schedules = cloud?.schedules ?? [:]
                        result.customCourses = cloud?.customCourses ?? [:]
                    }
                    if !context.options.preferences { result.preferences = cloud?.preferences }
                    if !context.options.laundryAccount { result.laundry = cloud?.laundry }
                    if !context.options.caches { result.caches = cloud?.caches }
                    return result.isEmpty ? nil : result
                }
                try checkActive(context)
                // Nothing downloaded in this pass may be applied to a cache the user has since
                // cleared, or to a session that no longer exists.
                guard await Self.isCacheCurrent(cache, token: context.cacheState) else { return }
                if let merged {
                    if context.options.timetable { try await timetable.applyCloudSnapshot(merged) }
                    try checkActive(context)
                    if context.options.preferences, let preferences = merged.preferences, preferences != localPreferences {
                        preferences.value.apply(modifiedAt: preferences.modifiedAt)
                    }
                    if context.options.laundryAccount, let laundry, let cloudLaundry = merged.laundry?.value {
                        await Self.applyLaundry(cloudLaundry, to: laundry, key: laundryKey)
                    }
                    if context.options.caches, let cache, let caches = merged.caches {
                        await Self.applyCaches(caches.value, to: cache)
                    }
                }
            }
            status = .current
            logger.notice("iCloud sync completed")
        } catch is CancellationError {
            if !Task.isCancelled, context.requestID == requestID { status = .waiting }
        } catch {
            guard !Task.isCancelled, context.requestID == requestID else { return }
            if (error as? CKError)?.code == .notAuthenticated {
                account = nil
                status = .unavailable
            } else {
                status = (error as? CKError)?.code == .serverRejectedRequest ? .serverRejected : .failed
                let failure = error as NSError
                logger.error("iCloud sync failed during \(stage, privacy: .public) (\(failure.domain, privacy: .public) \(failure.code, privacy: .public))")
            }
        }
    }

    /// Everything one synchronization pass is allowed to act on, fixed before any await. A pass
    /// that outlives its session, its options or its cache epoch stops instead of applying a
    /// mixture of old and new state.
    struct SyncContext: Sendable {
        let requestID: Int
        let sessionToken: UUID
        let studentID: String?
        let options: CloudSyncOptions
        let cacheState: CampusCache.State?
    }

    /// Throws when this pass may no longer continue: cancelled, sync switched off, superseded by
    /// a newer request, or the campus session changed underneath it.
    private func checkActive(_ context: SyncContext) throws {
        try Task.checkCancellation()
        guard context.requestID == requestID, context.sessionToken == sessionToken,
              UserDefaults.standard.bool(forKey: Self.enabledKey) else { throw CancellationError() }
    }

    /// True while the cache has not been cleared since the pass started. Read on the cache
    /// actor so the answer is consistent with what a subsequent write or import will see.
    private static func isCacheCurrent(_ cache: CampusCache?, token: CampusCache.State?) async -> Bool {
        guard let cache else { return true }
        guard let token else { return false }
        return await cache.state().generation == token.generation
    }

    // MARK: - 各块的构建与应用

    /// 物联网设备账户凭据的上云密钥：同一 Apple 账户在所有设备上算出同一把，换 Apple 账户则不同。
    private static func laundryKey(owner: String) -> SymmetricKey {
        if let cached = laundryKeys.value(for: owner) { return cached }
        let key = CloudPayloadCrypto.laundryKey(owner: owner)
        laundryKeys.cache(key, for: owner)
        return key
    }

    private static func localPreferences() -> CloudTimetable.Version<CloudPreferences> {
        let modifiedAt = UserDefaults.standard.object(forKey: CloudPreferences.modifiedAtKey) as? Date ?? .distantPast
        return .init(value: CloudPreferences.current(), modifiedAt: modifiedAt)
    }

    private static func localLaundry(_ laundry: LaundrySession, key: SymmetricKey) async -> CloudTimetable.Version<CloudLaundry>? {
        return await CloudPayloadCrypto.localLaundry(
            laundry.credential,
            preferences: UserDefaults.standard.data(forKey: "laundryPreferences.v1"),
            preferencesModifiedAt: UserDefaults.standard.object(forKey: "laundryPreferencesModifiedAt") as? Date ?? .distantPast,
            key: key
        )
    }

    private static func applyLaundry(_ cloud: CloudLaundry, to laundry: LaundrySession, key: SymmetricKey) async {
        let result = await CloudPayloadCrypto.openLaundry(cloud, key: key)
        if let credential = result.credential,
           laundry.credential?.userID != credential.userID || laundry.credential?.lastVerifiedAt != credential.lastVerifiedAt {
            try? laundry.signIn(credential)
        }
        if let data = result.preferences {
            UserDefaults.standard.set(data, forKey: "laundryPreferences.v1")
        }
    }

    /// 工具页缓存：整包按相对路径迁移，不依赖各页的具体类型；对端用本机密钥重新加密落盘。
    private static func localCaches(_ cache: CampusCache) async -> CloudTimetable.Version<CampusCache.Export>? {
        guard let export = await cache.exportForSync() else { return nil }
        return .init(value: export, modifiedAt: export.exportedAt)
    }

    private static func applyCaches(_ export: CampusCache.Export, to cache: CampusCache) async {
        await cache.importFromSync(export)
    }

    private func exchange<Value: Codable & Equatable & Sendable>(
        _ type: Value.Type,
        id name: String,
        database: CKDatabase,
        context: SyncContext,
        merge: (Value?) async throws -> Value?
    ) async throws -> Value? {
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
            try checkActive(context)
            let cloud: Value?
            if let existing {
                guard let asset = existing["payload"] as? CKAsset, let url = asset.fileURL else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                cloud = try await CloudPayloadCrypto.decode(type, from: url)
            } else {
                cloud = nil
            }
            try checkActive(context)
            let merged = try await merge(cloud)
            try checkActive(context)
            guard let merged, merged != cloud else { return merged }

            // CloudKit encrypts assets in the private database.
            let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: file) }
            try await CloudPayloadCrypto.encode(merged, to: file)
            // Sync may have been switched off, the session replaced, or the request superseded
            // while the file was written. An upload already committed cannot be undone.
            try checkActive(context)
            let record = existing ?? CKRecord(recordType: "FiveEggsSync", recordID: id)
            record["payload"] = CKAsset(fileURL: file)
            do {
                _ = try await database.save(record)
                try checkActive(context)
                return merged
            } catch let error as CKError where error.code == .serverRecordChanged && attempt < 2 {
                continue
            } catch {
                logger.error("CloudKit record save failed")
                throw error
            }
        }
        throw CKError(.serverRecordChanged)
    }
}
