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

/// 自定义考试和用电记录需主动开启，旧版设置缺少这些字段时保持关闭。
nonisolated struct CloudSyncOptions: Codable, Equatable, Sendable {
    var timetable = true
    var customCourses: Bool?
    var customExams: Bool?
    private(set) var meterHistoryAccounts: Set<String>?

    var preferences = true
    var laundryAccount = true
    var caches = true

    static let storageKey = "cloudSyncOptions.v1"

    func syncsHistory(for studentID: String) -> Bool {
        !studentID.isEmpty && meterHistoryAccounts?.contains(CloudPayloadCrypto.recordName(studentID: studentID)) == true
    }

    mutating func setHistorySync(_ enabled: Bool, for studentID: String) {
        guard !studentID.isEmpty else { return }
        var accounts = meterHistoryAccounts ?? []
        let key = CloudPayloadCrypto.recordName(studentID: studentID)
        if enabled { accounts.insert(key) } else { accounts.remove(key) }
        meterHistoryAccounts = accounts
    }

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
        case theme, palette, campus, currentCourseHDR, showOtherWeeks, autoStartLiveActivity

        var defaultsKey: String? {
            switch self {
            case .theme: CloudPreferences.themeKey
            case .palette: AppPalette.storageKey
            case .campus: TimetableCampus.storageKey
            case .currentCourseHDR: TimetableWeekGrid.currentCourseHDRKey
            case .showOtherWeeks: TimetableWeekGrid.showOtherWeeksKey
            case .autoStartLiveActivity:
                #if os(iOS)
                LaundryLiveActivities.autoStartKey
                #else
                nil
                #endif
            }
        }

        var isBoolean: Bool { self == .currentCourseHDR || self == .showOtherWeeks || self == .autoStartLiveActivity }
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

/// 物联网设备账户与偏好。钥匙串密钥与 CloudKit 密文分开同步。
nonisolated struct CloudLaundry: Codable, Equatable, Sendable {
    var encryptedCredential: Data?
    var credentialKeyID: UUID?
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
            result.credentialKeyID = lhs.credentialKeyID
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
                // A fresh export time alone is not a new version. Keep entry dates and
                // the clear epoch in the comparison, even when payload bytes match.
                if let remote = cloud.caches, merged.epoch == remote.value.epoch,
                   merged.entries == remote.value.entries { return remote }
                merged.exportedAt = max(local.modifiedAt, cloud.caches?.modifiedAt ?? .distantPast)
                return Version(value: merged, modifiedAt: merged.exportedAt)
            } ?? cloud.caches,
            acknowledgedCacheClears: cloud.acknowledgedCacheClears ?? acknowledgedCacheClears
        )
    }
}

nonisolated protocol CloudDeviceCredential: Codable, Sendable {
    static var recordSuffix: String { get }
    static var cloudBinding: Data { get }
    var verifiedAt: Date { get }
}

extension LaundryCredential: CloudDeviceCredential {
    nonisolated static var recordSuffix: String { "-laundry-v2" }
    nonisolated static var cloudBinding: Data { Data() } // Existing v2 records use no additional data.
    nonisolated var verifiedAt: Date { lastVerifiedAt }
}

extension SmartLaundryCredential: CloudDeviceCredential {
    nonisolated static var recordSuffix: String { "-ujing-v1" }
    nonisolated static var cloudBinding: Data { Data("fiveeggs.cloud.ujing.v1".utf8) }
    nonisolated var verifiedAt: Date { .distantPast }
}

/// Cloud payload serialization and credential encryption.
actor CloudPayloadCrypto {
    nonisolated static func recordName(studentID: String) -> String {
        "timetable-v1-" + SHA256.hash(data: Data(studentID.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func legacyLaundryKey(owner: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: Data(owner.utf8)),
            info: Data("fiveeggs.cloud.laundry.v1".utf8),
            outputByteCount: 32
        )
    }

    @concurrent static func decode<Value: Decodable & Sendable>(_ type: Value.Type, from url: URL) async throws -> Value {
        try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }

    @concurrent static func encode<Value: Encodable & Sendable>(_ value: Value, to url: URL) async throws {
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }

    @concurrent static func localLaundry<C: CloudDeviceCredential>(
        _ credential: C?,
        credentialModifiedAt: Date = .distantPast,
        preferences: Data?,
        preferencesModifiedAt: Date,
        key: SymmetricKey?,
        keyID: UUID? = nil
    ) async throws -> CloudTimetable.Version<CloudLaundry>? {
        var cloud = CloudLaundry()
        if let credential {
            guard let key, let keyID else { throw CloudLaundryKeyStore.KeyUnavailable() }
            cloud.encryptedCredential = try sealLaundry(credential, key: key)
            cloud.credentialKeyID = keyID
            cloud.credentialModifiedAt = max(credentialModifiedAt, credential.verifiedAt)
        } else if credentialModifiedAt != .distantPast {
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

    private static func sealLaundry<C: CloudDeviceCredential>(_ credential: C, key: SymmetricKey) throws -> Data {
        let sealed = try AES.GCM.seal(JSONEncoder().encode(credential), using: key, authenticating: C.cloudBinding)
        guard let combined = sealed.combined else { throw CocoaError(.fileWriteUnknown) }
        return combined
    }

    @concurrent static func openLaundry<C: CloudDeviceCredential>(_ cloud: CloudLaundry, key: SymmetricKey,
                                                                   as type: C.Type = LaundryCredential.self) async throws -> C? {
        guard let encrypted = cloud.encryptedCredential else { return nil }
        let plaintext = try AES.GCM.open(AES.GCM.SealedBox(combined: encrypted), using: key, authenticating: C.cloudBinding)
        return try JSONDecoder().decode(type, from: plaintext)
    }

    @concurrent static func migrateLaundry(_ legacy: CloudTimetable.Version<CloudLaundry>, owner: String,
                                           key: SymmetricKey, keyID: UUID) async throws -> CloudTimetable.Version<CloudLaundry> {
        var cloud = legacy.value
        if let credential = try await openLaundry(cloud, key: legacyLaundryKey(owner: owner)) {
            cloud.encryptedCredential = try sealLaundry(credential, key: key)
            cloud.credentialKeyID = keyID
        }
        return .init(value: cloud, modifiedAt: legacy.modifiedAt)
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
    private let logger = Logger(subsystem: "top.listfx.FiveEggs", category: "CloudSync")

    /// 首次启动时把开关写成打开。`@AppStorage` 与 `checkActive` 都只看 `enabledKey`，这样只有一处真相。
    static func ensureDefaultEnabled() {
        guard UserDefaults.standard.object(forKey: enabledKey) == nil else { return }
        UserDefaults.standard.set(true, forKey: enabledKey)
    }

    enum Status {
        case waiting, syncing, current, unavailable, accountChanged, serverRejected, quotaExceeded, offline, laundryKeyUnavailable, failed
    }

    static func failureStatus(_ error: Error) -> Status {
        guard let cloud = error as? CKError else { return .failed }
        // A batch can include cancelled siblings as well as the actual cause.
        let codes = cloud.code == .partialFailure
            ? cloud.partialErrorsByItemID?.values.compactMap { ($0 as? CKError)?.code } ?? []
            : [cloud.code]
        if codes.contains(.notAuthenticated) { return .unavailable }
        if codes.contains(.quotaExceeded) { return .quotaExceeded }
        if codes.contains(.networkUnavailable) || codes.contains(.networkFailure) { return .offline }
        if codes.contains(.serverRejectedRequest) { return .serverRejected }
        return .failed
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
    @ObservationIgnored private var recordCache = CloudRecordCache()
    var options = CloudSyncOptions.load() {
        didSet { options.save(); requestSync() }
    }

    @ObservationIgnored private var pendingChange: Task<Void, Never>?

    func localDataChanged() {
        pendingChange?.cancel()
        pendingChange = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.requestSync()
        }
    }

    func requestSync() {
        pendingChange?.cancel()
        pendingChange = nil
        requestID += 1
    }

    /// Call when the campus session is replaced or closed. Any pass still running for the
    /// previous session stops before its next check and before it uploads or applies anything.
    func sessionChanged() {
        recordCache = CloudRecordCache()
        sessionToken = UUID()
        requestSync()
    }

    func reset() {
        recordCache = CloudRecordCache()
        account = nil
        status = .waiting
        UserDefaults.standard.removeObject(forKey: Self.ownerKey)
        // Turning sync off must stop a pass that is still running, not just bump its request.
        sessionToken = UUID()
        requestSync()
    }

    func appleAccountChanged() {
        recordCache = CloudRecordCache()
        account = nil
        status = .waiting
        requestSync()
    }

    func maintainWhileActive(
        localAccount: CloudAccount?, timetable: TimetableModel?, customExams: CustomExamStore?,
        laundry: LaundrySession?, campusCard: CampusCardSession?, cache: CampusCache?
    ) async {
        while !Task.isCancelled {
            let activeRequest = requestID
            await synchronize(localAccount: localAccount, timetable: timetable, customExams: customExams,
                              laundry: laundry, campusCard: campusCard, cache: cache, request: activeRequest)
            do {
                try await Task.sleep(for: .seconds(60))
            } catch {
                return
            }
        }
    }

    private func synchronize(
        localAccount: CloudAccount?, timetable: TimetableModel?, customExams: CustomExamStore?,
        laundry: LaundrySession?, campusCard: CampusCardSession?, cache: CampusCache?, request: Int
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
        await performSynchronization(localAccount: localAccount, timetable: timetable, customExams: customExams,
                                     laundry: laundry, campusCard: campusCard, cache: cache, request: request)
    }

    private func performSynchronization(
        localAccount: CloudAccount?, timetable: TimetableModel?, customExams: CustomExamStore?,
        laundry: LaundrySession?, campusCard: CampusCardSession?, cache: CampusCache?, request: Int
    ) async {
        // Everything a pass may read is captured once here. Reading `options` or the account
        // mid-pass would mix a snapshot from before a change with one from after it.
        let context = SyncContext(requestID: request, sessionToken: sessionToken,
                                  options: options, cacheState: await cache?.state())
        status = .syncing
        var trace = AppDebug.Trace("cloud.sync")
        defer { trace?.finish() }
        var stage = "account status"
        do {
            let container = CKContainer(identifier: Self.containerID)
            let availability = try await container.accountStatus()
            try checkActive(context)
            guard availability == .available else {
                account = nil
                status = .unavailable
                trace?.result("unavailable")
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
            let check = { try self.checkActive(context) }
            let store = CloudKitRecordStore(database: container.privateCloudDatabase, owner: owner,
                                            cache: recordCache, checkActive: check)
            let tasks = CloudSyncTasks(store: store, checkActive: check)
            let recordName = localAccount.map { account in
                Self.recordNames.value(for: account.studentID)
                    ?? CloudPayloadCrypto.recordName(studentID: account.studentID)
            }
            if let recordName, let localAccount, timetable != nil {
                Self.recordNames.cache(recordName, for: localAccount.studentID)
                stage = "record metadata"
                var names = [CloudSyncTasks.accountID, recordName]
                if context.options.preferences { names.append(CloudSyncTasks.preferencesID) }
                if context.options.customExams == true, customExams != nil {
                    names.append(CloudSyncTasks.examsID(recordName))
                }
                try await store.prefetchMetadata(names)
            }
            stage = "campus account"
            account = try await tasks.syncAccount(localAccount)

            if let timetable, let localAccount, let recordName {
                if let campusCard, campusCard.syncEnabled {
                    stage = "manual electricity meter"
                    try await tasks.syncCampusMeter(campusCard, studentID: localAccount.studentID, recordName: recordName)
                }
                if let campusCard, context.options.syncsHistory(for: localAccount.studentID) {
                    stage = "electricity history"
                    try await tasks.syncMeterHistory(campusCard, studentID: localAccount.studentID, recordName: recordName)
                }
                if context.options.customExams == true, let customExams {
                    stage = "custom exams"
                    try await tasks.syncCustomExams(customExams, recordName: recordName)
                }
                stage = "timetable"
                let timetableSync = CloudTimetableSync(store: store, context: context, checkActive: check)
                let merged = try await timetableSync.synchronize(recordName: recordName, timetable: timetable, cache: cache)
                try check()
                if context.options.preferences {
                    stage = "preferences"
                    try await tasks.syncPreferences(legacy: merged?.preferences)
                }
                if context.options.laundryAccount, let laundry {
                    stage = "IoT credentials"
                    try await tasks.syncLaundry(laundry, legacy: merged?.laundry, owner: owner, recordName: recordName)
                }
            }
            try check()
            status = .current
            trace?.result("success")
            logger.notice("iCloud sync completed")
        } catch is CancellationError {
            trace?.result("cancelled")
            if !Task.isCancelled, context.requestID == requestID { status = .waiting }
        } catch is CloudLaundryKeyStore.KeyUnavailable {
            trace?.result("keyUnavailable")
            if !Task.isCancelled, context.requestID == requestID { status = .laundryKeyUnavailable }
        } catch {
            trace?.failure(error)
            guard !Task.isCancelled, context.requestID == requestID else { return }
            status = Self.failureStatus(error)
            if status == .unavailable {
                account = nil
            } else {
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
        guard pendingChange == nil, context.requestID == requestID, context.sessionToken == sessionToken,
              UserDefaults.standard.bool(forKey: Self.enabledKey) else { throw CancellationError() }
    }

}
