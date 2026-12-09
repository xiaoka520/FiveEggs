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
    var customCourses: Bool?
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

    private static let legacyModifiedAtKey = "cloudPreferencesModifiedAt"
    private static let fieldDatesKey = "cloudPreferenceFieldDates.v1"

    enum Field: String, CaseIterable {
        case theme, palette, campus, currentCourseHDR, autoStartLiveActivity

        var defaultsKey: String? {
            switch self {
            case .theme: CloudPreferences.themeKey
            case .palette: AppPalette.storageKey
            case .campus: TimetableCampus.storageKey
            case .currentCourseHDR: TimetableWeekGrid.currentCourseHDRKey
            case .autoStartLiveActivity:
                #if os(iOS)
                LaundryLiveActivities.autoStartKey
                #else
                nil
                #endif
            }
        }

        var isBoolean: Bool { self == .currentCourseHDR || self == .autoStartLiveActivity }
    }

    struct Fields: Codable, Equatable, Sendable {
        var values: [String: CloudTimetable.Version<String>] = [:]

        init(legacy: CloudTimetable.Version<CloudPreferences>? = nil) {
            guard let legacy else { return }
            let value = legacy.value
            let entries: [(Field, String?)] = [
                (.theme, value.themeRawValue), (.palette, value.paletteRawValue), (.campus, value.campusRawValue),
                (.currentCourseHDR, value.currentCourseHDR.map { String($0) }),
                (.autoStartLiveActivity, value.autoStartLiveActivity.map { String($0) })
            ]
            for (field, value) in entries {
                if let value { values[field.rawValue] = .init(value: value, modifiedAt: legacy.modifiedAt) }
            }
        }

        func merging(_ other: Self) -> Self {
            var result = self
            result.values.merge(other.values) { first, second in
                if first.modifiedAt == second.modifiedAt { return first.value >= second.value ? first : second }
                return first.modifiedAt > second.modifiedAt ? first : second
            }
            return result
        }
    }

    private static func fieldDates() -> [String: Date] {
        guard let data = UserDefaults.standard.data(forKey: fieldDatesKey) else { return [:] }
        return (try? JSONDecoder().decode([String: Date].self, from: data)) ?? [:]
    }

    private static func saveFieldDates(_ dates: [String: Date]) {
        if let data = try? JSONEncoder().encode(dates) {
            UserDefaults.standard.set(data, forKey: fieldDatesKey)
        }
    }

    static func localFields() -> Fields {
        let defaults = UserDefaults.standard
        let dates = fieldDates()
        let legacyDate = defaults.object(forKey: legacyModifiedAtKey) as? Date ?? .distantPast
        var fields = Fields()
        for field in Field.allCases {
            guard let key = field.defaultsKey else { continue }
            let value = field.isBoolean ? (defaults.object(forKey: key) as? Bool).map { String($0) }
                : defaults.string(forKey: key)
            if let value {
                fields.values[field.rawValue] = .init(value: value, modifiedAt: dates[field.rawValue] ?? legacyDate)
            }
        }
        return fields
    }

    static func apply(_ remote: Fields) {
        let defaults = UserDefaults.standard
        let local = localFields()
        let merged = local.merging(remote)
        var dates = fieldDates()
        for field in Field.allCases {
            guard let key = field.defaultsKey, let version = merged.values[field.rawValue],
                  version != local.values[field.rawValue] else { continue }
            if field.isBoolean {
                guard let value = Bool(version.value) else { continue }
                defaults.set(value, forKey: key)
            } else {
                defaults.set(version.value, forKey: key)
            }
            dates[field.rawValue] = version.modifiedAt
        }
        saveFieldDates(dates)
    }

    static func touch(_ field: Field) {
        var dates = fieldDates()
        let previous = localFields().values[field.rawValue]?.modifiedAt ?? .distantPast
        dates[field.rawValue] = max(.now, previous.addingTimeInterval(0.001))
        saveFieldDates(dates)
    }
}

/// 物联网设备账户与偏好。凭据用 CloudKit 用户记录派生的密钥加密后上云，对端拿到后再用本机密钥落盘。
nonisolated struct CloudLaundry: Codable, Equatable, Sendable {
    /// AES-GCM 密文（combined），密钥由 `CloudSync.laundryKey` 派生。
    var encryptedCredential: Data?
    var credentialModifiedAt: Date = .distantPast
    var signedOut: Bool?
    var preferences: Data?
    var preferencesModifiedAt: Date = .distantPast
    static let preferencesDateKey = "laundryPreferencesModifiedAt"

    private var hasCredentialState: Bool { encryptedCredential != nil || signedOut == true }

    static func merge(
        _ local: CloudTimetable.Version<Self>?, _ remote: CloudTimetable.Version<Self>?
    ) -> CloudTimetable.Version<Self>? {
        guard let local else { return remote }
        guard let remote else { return local }
        var result = remote.value
        let lhs = local.value
        if lhs.hasCredentialState && (
            !result.hasCredentialState || lhs.credentialModifiedAt > result.credentialModifiedAt ||
                (lhs.credentialModifiedAt == result.credentialModifiedAt && lhs.signedOut == true)
        ) {
            result.encryptedCredential = lhs.encryptedCredential
            result.signedOut = lhs.signedOut
            result.credentialModifiedAt = lhs.credentialModifiedAt
        }
        if let data = lhs.preferences,
           result.preferences == nil || lhs.preferencesModifiedAt > result.preferencesModifiedAt {
            result.preferences = data
            result.preferencesModifiedAt = lhs.preferencesModifiedAt
        }
        return .init(value: result, modifiedAt: max(result.credentialModifiedAt, result.preferencesModifiedAt))
    }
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
    var courseEntries: CustomCourses?

    typealias CustomCourses = [String: [String: CustomCourse]]

    struct CustomCourse: Codable, Equatable, Sendable {
        var meeting: CourseMeeting?
        let position: Int
        var modifiedAt: Date

        static func latest(_ local: Self, _ cloud: Self) -> Self {
            if local.modifiedAt != cloud.modifiedAt { return local.modifiedAt > cloud.modifiedAt ? local : cloud }
            if local.meeting == nil { return local }
            if cloud.meeting == nil { return cloud }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            guard let lhs = try? encoder.encode(local), let rhs = try? encoder.encode(cloud) else { return cloud }
            return lhs.lexicographicallyPrecedes(rhs) ? cloud : local
        }
    }

    static func migrateCourses(_ legacy: [String: Version<[CourseMeeting]>]) -> CustomCourses {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return legacy.mapValues { version in
            var occurrences: [String: Int] = [:]
            var entries: [String: CustomCourse] = [:]
            for (index, meeting) in version.value.enumerated() {
                guard let data = try? encoder.encode(meeting) else { continue }
                let digest = SHA256.hash(data: data).description
                let occurrence = occurrences[digest, default: 0]
                occurrences[digest] = occurrence + 1
                entries["legacy-\(digest)-\(occurrence)"] = .init(meeting: meeting, position: index, modifiedAt: version.modifiedAt)
            }
            return entries
        }
    }

    static func mergeCourses(_ first: CustomCourses, _ second: CustomCourses) -> CustomCourses {
        first.merging(second) { $0.merging($1, uniquingKeysWith: CustomCourse.latest) }
    }
    // 以下三块为 v2 新增；旧记录没有这些字段，解码为 nil 即可。
    var preferences: Version<CloudPreferences>?
    var laundry: Version<CloudLaundry>?
    var caches: Version<CampusCache.Export>?
    var acknowledgedCacheClears: [UUID]?

    var cacheEpoch: UInt64 { caches?.value.epoch ?? 0 }

    /// CloudKit's conditional save serializes this operation across devices. Keeping the
    /// request ID in the saved record makes a retry after an interrupted acknowledgement safe.
    mutating func applyCacheClear(_ request: UUID, localEpoch: UInt64) throws {
        if acknowledgedCacheClears?.contains(request) == true { return }
        let (epoch, overflow) = max(cacheEpoch, localEpoch).addingReportingOverflow(1)
        guard !overflow else { throw CocoaError(.fileWriteUnknown) }
        terms = nil
        schedules = [:]
        let date = Date.now
        caches = .init(value: .init(entries: [:], exportedAt: date, epoch: epoch), modifiedAt: date)
        acknowledgedCacheClears = (acknowledgedCacheClears ?? []) + [request]
    }

    mutating func removeLegacyTimetableCacheEntries() {
        guard let caches else { return }
        var export = caches.value
        export.entries = export.entries.filter { !CampusCacheStorage.isTimetablePath($0.key) }
        self.caches = .init(value: export, modifiedAt: caches.modifiedAt)
    }

    var isEmpty: Bool {
        terms == nil && schedules.isEmpty && customCourses.isEmpty
            && courseEntries?.isEmpty != false && preferences == nil && laundry == nil && caches == nil
    }

    func merging(cloud: Self) -> Self {
        let legacy = customCourses.merging(cloud.customCourses) { local, remote in
            // Older installs only stored course arrays, without an edit date.
            if local.modifiedAt == .distantPast, remote.modifiedAt == .distantPast {
                return Version(
                    value: remote.value + local.value.filter { !remote.value.contains($0) },
                    modifiedAt: .distantPast
                )
            }
            return Version.latest(local, remote) ?? remote
        }
        var courses = courseEntries
        if let local = courses {
            let cloudCourses = cloud.courseEntries ?? Self.migrateCourses(legacy)
            var migrated = local
            if cloud.courseEntries == nil {
                // A newer legacy term snapshot may contain deletions. Preserve edits made
                // with course IDs while replacing rows that only came from the old snapshot.
                let originalCourses = Self.migrateCourses(customCourses)
                for (term, version) in cloud.customCourses
                    where version.modifiedAt > (customCourses[term]?.modifiedAt ?? .distantPast) {
                    let original = originalCourses[term] ?? [:]
                    for (id, entry) in original where migrated[term]?[id] == entry {
                        migrated[term]?[id] = nil
                    }
                }
            }
            courses = Self.mergeCourses(migrated, cloudCourses)
        } else {
            courses = cloud.courseEntries
        }
        return Self(
            terms: Version.latest(terms, cloud.terms),
            schedules: schedules.merging(cloud.schedules) { Version.latest($0, $1) ?? $1 },
            customCourses: courses == nil ? legacy : cloud.customCourses,
            courseEntries: courses,
            preferences: Version.latest(preferences, cloud.preferences),
            laundry: CloudLaundry.merge(laundry, cloud.laundry),
            caches: caches.map { local in
                var merged = local.value.merging(cloud.caches?.value ?? CampusCache.Export(entries: [:], exportedAt: .distantPast))
                merged.exportedAt = max(local.modifiedAt, cloud.caches?.modifiedAt ?? .distantPast)
                return Version(value: merged, modifiedAt: merged.exportedAt)
            } ?? cloud.caches,
            acknowledgedCacheClears: cloud.acknowledgedCacheClears ?? acknowledgedCacheClears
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
        credentialModifiedAt: Date = .distantPast,
        preferences: Data?,
        preferencesModifiedAt: Date,
        key: SymmetricKey
    ) -> CloudTimetable.Version<CloudLaundry>? {
        var cloud = CloudLaundry()
        if let credential, let plaintext = try? JSONEncoder().encode(credential),
           let sealed = try? AES.GCM.seal(plaintext, using: key),
           let combined = sealed.combined {
            cloud.encryptedCredential = combined
            cloud.credentialModifiedAt = max(credentialModifiedAt, credential.lastVerifiedAt)
        } else if credential == nil, credentialModifiedAt != .distantPast {
            cloud.signedOut = true
            cloud.credentialModifiedAt = credentialModifiedAt
        }
        if let preferences {
            cloud.preferences = preferences
            cloud.preferencesModifiedAt = preferencesModifiedAt
        }
        return cloud.encryptedCredential == nil && cloud.signedOut != true && cloud.preferences == nil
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
    @ObservationIgnored private var isSynchronizing = false
    @ObservationIgnored private var synchronizationWaiters: [UUID: AsyncStream<Void>.Continuation] = [:]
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
        while isSynchronizing {
            guard !Task.isCancelled, request == requestID else { return }
            let id = UUID()
            let (completion, waiter) = AsyncStream<Void>.makeStream()
            synchronizationWaiters[id] = waiter
            var iterator = completion.makeAsyncIterator()
            _ = await iterator.next()
            synchronizationWaiters.removeValue(forKey: id)
        }
        guard !Task.isCancelled, request == requestID else { return }
        isSynchronizing = true
        defer {
            isSynchronizing = false
            let waiters = synchronizationWaiters.values
            synchronizationWaiters.removeAll()
            for waiter in waiters { waiter.finish() }
        }
        await performSynchronization(localAccount: localAccount, timetable: timetable, laundry: laundry, cache: cache, request: request)
    }

    private func performSynchronization(
        localAccount: CloudAccount?, timetable: TimetableModel?, laundry: LaundrySession?, cache: CampusCache?, request: Int
    ) async {
        // Everything a pass may read is captured once here. Reading `options` or the account
        // mid-pass would mix a snapshot from before a change with one from after it.
        let context = SyncContext(requestID: request, sessionToken: sessionToken,
                                  options: options, cacheState: await cache?.state())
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
                let metadata: CampusCache.SyncMetadata?
                if let cache, let expected = context.cacheState {
                    metadata = try await cache.syncMetadata(expected: expected)
                } else {
                    metadata = nil
                }
                let localEpoch = metadata?.epoch ?? 0
                let pendingClear = metadata?.pendingClear
                let syncCourses = context.options.customCourses ?? context.options.timetable
                let merged = try await exchange(CloudTimetable.self, id: recordName, database: database, context: context) { cloud async throws -> CloudTimetable? in
                    guard await Self.isCacheCurrent(cache, token: context.cacheState) else { throw CancellationError() }
                    var remote = cloud ?? CloudTimetable()
                    remote.removeLegacyTimetableCacheEntries()
                    var local = CloudTimetable()
                    if context.options.timetable, pendingClear == nil, localEpoch >= remote.cacheEpoch {
                        local = await timetable.cloudSnapshot()
                    }
                    local.customCourses = syncCourses ? timetable.legacyCourseSnapshot() : [:]
                    local.courseEntries = syncCourses ? timetable.customCourseSnapshot() : nil
                    if context.options.laundryAccount, let laundry {
                        local.laundry = await Self.localLaundry(laundry, key: laundryKey)
                    }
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
                try checkActive(context)
                if let merged {
                    var applyToken = context.cacheState
                    if let cache, let expected = applyToken, var export = merged.caches?.value {
                        if !context.options.caches { export.entries = [:] }
                        let acknowledged = pendingClear.flatMap {
                            merged.acknowledgedCacheClears?.contains($0) == true ? $0 : nil
                        }
                        applyToken = try await cache.importFromSync(export, expected: expected, acknowledgedClear: acknowledged)
                    }
                    if let applyToken, applyToken.generation != context.cacheState?.generation {
                        await timetable.reloadClearedCache(expected: applyToken)
                    }
                    try checkActive(context)
                    if syncCourses { try timetable.applyCustomCourseSnapshot(merged) }
                    if let applyToken {
                        if context.options.timetable {
                            try await timetable.applyCloudSnapshot(merged, expected: applyToken) {
                                try self.checkActive(context)
                            }
                        }
                    }
                    try checkActive(context)
                    if context.options.laundryAccount, let laundry, let cloudLaundry = merged.laundry?.value {
                        try await Self.applyLaundry(cloudLaundry, to: laundry, key: laundryKey) {
                            try self.checkActive(context)
                        }
                    }
                }
                if context.options.preferences {
                    stage = "preferences"
                    let preferences = try await exchange(CloudPreferences.Fields.self, id: "preferences-v1",
                                                        database: database, context: context) { cloud in
                        CloudPreferences.localFields().merging(cloud ?? .init(legacy: merged?.preferences))
                    }
                    try checkActive(context)
                    if let preferences { CloudPreferences.apply(preferences) }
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

    private static func localLaundry(_ laundry: LaundrySession, key: SymmetricKey) async -> CloudTimetable.Version<CloudLaundry>? {
        return await CloudPayloadCrypto.localLaundry(
            laundry.credential,
            credentialModifiedAt: laundry.credentialModifiedAt,
            preferences: UserDefaults.standard.data(forKey: "laundryPreferences.v1"),
            preferencesModifiedAt: UserDefaults.standard.object(forKey: CloudLaundry.preferencesDateKey) as? Date ?? .distantPast,
            key: key
        )
    }

    private static func applyLaundry(
        _ cloud: CloudLaundry, to laundry: LaundrySession, key: SymmetricKey, checkActive: () throws -> Void
    ) async throws {
        let result = await CloudPayloadCrypto.openLaundry(cloud, key: key)
        try checkActive()
        if let data = result.preferences {
            LaundryPreferences.shared.applyCloud(data, modifiedAt: cloud.preferencesModifiedAt)
        }
        if cloud.signedOut == true {
            try await laundry.applyCloudCredential(nil, modifiedAt: cloud.credentialModifiedAt)
        } else if let credential = result.credential {
            try await laundry.applyCloudCredential(credential, modifiedAt: cloud.credentialModifiedAt)
        }
    }

    /// 工具页缓存：整包按相对路径迁移，不依赖各页的具体类型；对端用本机密钥重新加密落盘。
    private static func localCaches(_ cache: CampusCache) async -> CloudTimetable.Version<CampusCache.Export>? {
        guard let export = await cache.exportForSync() else { return nil }
        return .init(value: export, modifiedAt: export.exportedAt)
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
                let result = try await database.modifyRecords(saving: [record], deleting: [],
                                                              savePolicy: .ifServerRecordUnchanged, atomically: true)
                if let saved = result.saveResults[id] {
                    _ = try saved.get()
                } else {
                    throw CKError(.internalError)
                }
                try checkActive(context)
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
