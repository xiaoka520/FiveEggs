import CloudKit
import Foundation
import Testing
import WUSTFoundation
@testable import FiveEggs

@MainActor
private final class MemoryRecords: CloudRecordStore {
    var records: [String: Data] = [:]
    var beforeReturn: () async throws -> Void = {}

    func exchange<Value: Codable & Equatable & Sendable>(
        _ type: Value.Type, id name: String, merge: (Value?) async throws -> Value?
    ) async throws -> Value? {
        let old = try records[name].map { try JSONDecoder().decode(type, from: $0) }
        let value = try await merge(old)
        if let value, old != value { records[name] = try JSONEncoder().encode(value) }
        try await beforeReturn()
        return value
    }
}

@MainActor
struct CloudRecordStoreTests {
    @Test func batchFailureReportsUnderlyingCloudIssue() {
        func batch(_ codes: [CKError.Code]) -> CKError {
            let failures = Dictionary(uniqueKeysWithValues: codes.enumerated().map { (String($0.offset), CKError($0.element)) })
            return CKError(.partialFailure, userInfo: [CKPartialErrorsByItemIDKey: failures])
        }
        #expect(CloudSync.failureStatus(batch([.batchRequestFailed, .quotaExceeded])) == .quotaExceeded)
        #expect(CloudSync.failureStatus(batch([.quotaExceeded, .notAuthenticated])) == .unavailable)
        #expect(CloudSync.failureStatus(batch([.networkFailure])) == .offline)
        #expect(CloudSync.failureStatus(CKError(.serverRejectedRequest)) == .serverRejected)
        #expect(CloudSync.failureStatus(CKError(.partialFailure)) == .failed)
    }

    @Test func coalescesLocalChangesAndHonorsImmediateRequests() async throws {
        let sync = CloudSync()
        sync.localDataChanged()
        sync.localDataChanged()
        #expect(sync.requestID == 0)
        for _ in 0..<100 where sync.requestID == 0 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(sync.requestID == 1)
        sync.localDataChanged()
        sync.requestSync()
        #expect(sync.requestID == 2)
        try await Task.sleep(for: .milliseconds(500))
        #expect(sync.requestID == 2)
    }


    @Test func additionalMeterSyncDoesNotUploadDefaultOrReviveRemoval() async throws {
        let store = MemoryRecords()
        let tasks = CloudSyncTasks(store: store, checkActive: {})
        let id = UUID().uuidString
        let item = CampusMeterPreferences.item(for: id)
        let session = CampusCardSession(studentID: id)
        let consent = CampusCardSync(studentID: id)
        defer { try? item.remove(); try? consent.clearDevice(); session.close() }
        let decoder = JSONDecoder()
        func bookmark(_ room: String) throws -> CampusElectricityLocation.Bookmark {
            try decoder.decode(CampusElectricityLocation.Bookmark.self, from:
                Data(#"{"address":"\#(room)","fields":{"room":"\#(room)"}}"#.utf8))
        }
        let first = try bookmark("school-default")
        let second = try bookmark("manual")
        let other = try bookmark("another-default")
        let time = Date(timeIntervalSince1970: 500)
        var local = CampusMeterPreferences(account: "card", primary: first, additional: second, additionalModifiedAt: time)
        func save() throws { try item.write(JSONEncoder().encode(local)) }
        func read() throws -> CampusMeterPreferences {
            try decoder.decode(CampusMeterPreferences.self, from: try #require(try item.read()))
        }
        func sync() async throws {
            try await tasks.syncCampusMeter(session, studentID: id, recordName: "student")
        }
        try save()
        try await sync()
        #expect(store.records.isEmpty)
        try consent.setEnabled(true)
        let otherID = UUID().uuidString
        let otherItem = CampusMeterPreferences.item(for: otherID)
        defer { try? otherItem.remove() }
        try otherItem.write(JSONEncoder().encode(local))
        try await tasks.syncCampusMeter(session, studentID: otherID, recordName: "wrong-owner")
        #expect(store.records.isEmpty)
        try await sync()
        let payload = try #require(store.records.values.first)
        #expect(!String(decoding: payload, as: UTF8.self).contains("school-default"))
        local = .init(account: "card", primary: other, additional: nil)
        try save()
        try await sync()
        let imported = try read()
        #expect(imported.primary == other)
        #expect(imported.additional == second)
        local.additionalModifiedAt = time.addingTimeInterval(20)
        try save()
        try await sync()
        local = imported
        try save()
        try await sync()
        #expect(try read().additional == nil)
        local = .init(account: "different", primary: first, additional: nil)
        try save()
        try await sync()
        #expect(try read() == local)
        local = imported
        try save()
        store.beforeReturn = { session.close() }
        try await sync()
        #expect(try read() == imported)
    }


    @Test func snapshotRequiresMatchingOwnerRecordAndServerVersion() {
        let cache = CloudRecordCache()
        cache.update("first", name: "a", owner: "user", tag: "1")
        #expect(cache.value(String.self, name: "a", owner: "user", tag: "1") == "first")
        #expect(cache.value(String.self, name: "b", owner: "user", tag: "1") == nil)
        #expect(cache.value(String.self, name: "a", owner: "other", tag: "1") == nil)
        #expect(cache.value(String.self, name: "a", owner: "user", tag: "2") == nil)
        cache.update("second", name: "a", owner: "user", tag: "2")
        #expect(cache.value(String.self, name: "a", owner: "user", tag: "1") == nil)
        #expect(cache.value(String.self, name: "a", owner: "user", tag: "2") == "second")
        cache.update("untagged", name: "a", owner: "user", tag: nil)
        #expect(!cache.contains("a", owner: "user"))
    }

    @Test func preferencesAreIdempotentAndStopWhenDisabled() async throws {
        let store = MemoryRecords()
        var enabled = true
        let tasks = CloudSyncTasks(store: store) {
            guard enabled else { throw CancellationError() }
        }
        var local = CloudPreferences.Fields()
        local.values["theme"] = .init(value: "light", modifiedAt: .now)
        var applied: [CloudPreferences.Fields] = []
        try await tasks.syncPreferences(legacy: nil, read: { local }, apply: { applied.append($0) })
        try await tasks.syncPreferences(legacy: nil, read: { .init() }, apply: { applied.append($0) })
        store.beforeReturn = { enabled = false }
        await #expect(throws: CancellationError.self) {
            try await tasks.syncPreferences(legacy: nil, read: { local }, apply: { applied.append($0) })
        }
        #expect(applied == [local, local])
    }

    @Test func deviceSyncRejectsAnotherStudentOrClosedSessionBeforeExchange() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MemoryRecords()
        let tasks = CloudSyncTasks(store: store, checkActive: {})
        let session = LaundrySession(studentID: suite, defaults: defaults)
        session.preferences.select(.init(id: "fixture", name: "shop", page: 1))
        let correct = CloudPayloadCrypto.recordName(studentID: suite)
        let wrong = CloudPayloadCrypto.recordName(studentID: "other")
        await #expect(throws: CancellationError.self) {
            try await tasks.syncLaundry(session, legacy: nil, owner: "owner", recordName: wrong)
        }
        #expect(store.records.isEmpty)
        try await tasks.syncLaundry(session, legacy: nil, owner: "owner", recordName: correct)
        #expect(store.records.keys.sorted() == [correct + "-laundry-v2"])
        session.close()
        await #expect(throws: CancellationError.self) {
            try await tasks.syncLaundry(session, legacy: nil, owner: "owner", recordName: correct)
        }
    }

    @Test func accountAndLaundryUseSeparateRecords() async throws {
        let store = MemoryRecords()
        let tasks = CloudSyncTasks(store: store, checkActive: {})
        let date = Date(timeIntervalSinceReferenceDate: 100)
        let account = CloudAccount(studentID: "A", lastLoginAt: date)
        _ = try await tasks.syncAccount(account)
        let older = CloudAccount(studentID: "B", lastLoginAt: .distantPast)
        #expect(try await tasks.syncAccount(older) == account)
        let data = Data([1, 2])
        let local = CloudSyncTasks.LaundrySnapshot(credential: nil, modifiedAt: date,
                                                   preferences: data, preferencesDate: date)
        var applied: Data?
        var signedOut: Date?
        try await tasks.syncLaundry(local, legacy: nil, owner: "owner", recordName: "test",
                                    applyPreferences: { value, _ in applied = value },
                                    applyCredential: { _, timestamp in signedOut = timestamp })
        #expect(applied == data)
        #expect(signedOut == date)
        let ujingDate = date.addingTimeInterval(1)
        let floorPreferences = Data([3, 4])
        var syncedFloors: Data?
        let ujing = CloudSyncTasks.DeviceSnapshot<SmartLaundryCredential>(
            credential: nil, modifiedAt: ujingDate, preferences: floorPreferences, preferencesDate: ujingDate)
        var ujingSignOut: Date?
        try await tasks.syncLaundry(ujing, legacy: nil, owner: "owner", recordName: "test",
                                    applyPreferences: { data, _ in syncedFloors = data },
                                    applyCredential: { _, timestamp in ujingSignOut = timestamp })
        #expect(syncedFloors == floorPreferences)
        #expect(ujingSignOut == ujingDate)
        #expect(Set(store.records.keys) == ["recent-account-v1", "test-laundry-v2", "test-ujing-v1"])
        let original = try #require(store.records["test-laundry-v2"])
        #expect(try JSONDecoder().decode(CloudTimetable.Version<CloudLaundry>.self, from: original).value.preferences == data)
    }

    @Test(arguments: [true, false])
    func supersededRoundDoesNotApplyCourses(clear: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let id = UUID().uuidString
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removeObject(forKey: "timetable.customCourses." + id)
        }
        let cache = CampusCache(studentID: id, root: root)
        let model = TimetableModel(fetchTerms: { throw CancellationError() }, fetchTimetable: { _ in throw CancellationError() },
                                   fetchCalendar: { throw CancellationError() }, cache: cache)
        let store = MemoryRecords()
        let course = CourseMeeting(name: "Class", weekday: .monday, weeks: [1], sections: [1])
        let remote = CloudTimetable(courseEntries: ["term": ["id": .init(meeting: course, position: 0, modifiedAt: .now)]])
        store.records[id] = try JSONEncoder().encode(remote)
        var session = UUID()
        let context = CloudSync.SyncContext(requestID: 1, sessionToken: session, options: .init(),
                                            cacheState: await cache.state())
        let sync = CloudTimetableSync(store: store, context: context) {
            guard context.sessionToken == session else { throw CancellationError() }
        }
        store.beforeReturn = {
            if clear { try await cache.clear() } else { session = UUID() }
        }
        await #expect(throws: CancellationError.self) {
            try await sync.synchronize(recordName: id, timetable: model, cache: cache)
        }
        #expect(model.customCourseSnapshot().isEmpty)
        store.beforeReturn = {}
        let fresh = CloudSync.SyncContext(requestID: 2, sessionToken: session, options: .init(),
                                         cacheState: await cache.state())
        let retry = CloudTimetableSync(store: store, context: fresh, checkActive: {})
        _ = try await retry.synchronize(recordName: id, timetable: model, cache: cache)
        #expect(model.customCourseSnapshot()["term"]?["id"]?.meeting == course)
    }
}

extension CloudRecordStoreTests {
    @Test func customExamsMigrateMergeAndStayDeleted() async throws {
        let suite = UUID().uuidString
        let second = UUID().uuidString
        let a = try #require(UserDefaults(suiteName: suite))
        let b = try #require(UserDefaults(suiteName: second))
        defer {
            a.removePersistentDomain(forName: suite)
            b.removePersistentDomain(forName: second)
        }
        var old = CustomExam(term: "term", campus: .qingshan)
        old.name = "英语"
        old.seat = "74"
        a.set(try JSONEncoder().encode([old]), forKey: "exams.custom." + AcademicEvent.digest("A"))
        let first = CustomExamStore(studentID: "A", defaults: a)
        let other = CustomExamStore(studentID: "A", defaults: b)
        let records = MemoryRecords()
        let tasks = CloudSyncTasks(store: records, checkActive: {})
        var requests = 0
        other.onLocalChange = { requests += 1 }
        try await tasks.syncCustomExams(first, recordName: "A")
        try await tasks.syncCustomExams(other, recordName: "A")
        #expect(other.entries == [old])
        #expect(requests == 0)
        var added = CustomExam(term: "term", campus: .huangjiahu)
        added.name = "数学"
        try first.save(added)
        old.room = "11502"
        try other.save(old)
        #expect(requests == 1)
        try await tasks.syncCustomExams(first, recordName: "A")
        try await tasks.syncCustomExams(other, recordName: "A")
        #expect(other.entries.count == 2)
        #expect(other.entries.contains(old))
        try other.save(old, deleting: true)
        try await tasks.syncCustomExams(other, recordName: "A")
        try await tasks.syncCustomExams(first, recordName: "A")
        #expect(first.entries == [added])
        let restored = CustomExamStore(studentID: "A", defaults: a)
        #expect(restored.snapshot == other.snapshot)
        let isolated = CustomExamStore(studentID: "B", defaults: a)
        try await tasks.syncCustomExams(isolated, recordName: "B")
        #expect(isolated.entries.isEmpty)
        #expect(records.records.count == 1)
    }

    @Test func customExamsRespectCancellationAndInFlightEdits() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let records = MemoryRecords()
        let local = CustomExamStore(studentID: "A", defaults: defaults)
        let remote = CustomExamStore(studentID: "A", defaults: defaults)
        var exam = CustomExam(term: "term", campus: .qingshan)
        exam.name = "英语"
        var active = true
        let tasks = CloudSyncTasks(store: records) { if !active { throw CancellationError() } }
        try remote.save(exam)
        try await tasks.syncCustomExams(remote, recordName: "A")
        records.beforeReturn = { active = false }
        await #expect(throws: CancellationError.self) {
            try await tasks.syncCustomExams(local, recordName: "A")
        }
        #expect(local.entries.isEmpty)
        active = true
        records.beforeReturn = { try local.save(exam, deleting: true) }
        try await tasks.syncCustomExams(local, recordName: "A")
        #expect(local.entries.isEmpty)
        #expect(local.snapshot.count == 1)
    }
}

extension CloudRecordStoreTests {
    @Test func meterSyncOptInIsAccountScoped() throws {
        let old = Data(#"{"timetable":true,"preferences":false,"laundryAccount":true,"caches":true}"#.utf8)
        var options = try JSONDecoder().decode(CloudSyncOptions.self, from: old)
        #expect(!options.syncsHistory(for: "a"))
        options.setHistorySync(true, for: "a")
        options = try JSONDecoder().decode(CloudSyncOptions.self, from: JSONEncoder().encode(options))
        #expect(options.syncsHistory(for: "a"))
        #expect(!options.syncsHistory(for: "b"))
        #expect(!options.preferences)
        options.setHistorySync(false, for: "a")
        #expect(!options.syncsHistory(for: "a"))
    }

    @Test func meterDailyMergeAndEstimates() throws {
        let now = Date(timeIntervalSince1970: 1800000000)
        let today = MeterSample.start(daysAgo: 0, now: now)
        let older = MeterSample(date: today.addingTimeInterval(-1), quantity: 20, balance: 99)
        let early = MeterSample(date: today, quantity: 19, balance: 10, measuredBalance: false)
        let late = MeterSample(date: today.addingTimeInterval(60), quantity: 18, balance: 9, measuredBalance: true)
        let expired = MeterSample(date: MeterSample.start(daysAgo: 30, now: now), quantity: 22, balance: nil)
        let local = CloudMeterHistory(samples: [expired, older, early], reminder: .init(value: true, modifiedAt: today))
        let remote = CloudMeterHistory(samples: [late], reminder: .init(value: false, modifiedAt: late.date))
        let merged = try #require(local.merging(remote, now: now))
        #expect(merged == remote.merging(local, now: now))
        #expect(merged == merged.merging(local, now: now))
        #expect(merged.samples.map(\.quantity) == [20, 18])
        #expect(merged.samples.map(\.balance) == [nil, 9])
        #expect(local.merging(nil, now: now)?.samples.last?.balance == nil)
        #expect(merged.reminder?.value == false)
    }

    @Test func meterHistoryIsolatesMetersAndKeepsReadingsTakenDuringSync() async throws {
        let id = UUID().uuidString
        let store = MemoryRecords()
        let tasks = CloudSyncTasks(store: store, checkActive: {})
        let session = CampusCardSession(studentID: id)
        defer { session.close(); try? CampusCardSync(studentID: id).clearMeters() }
        let saved = CampusMeterPreferences.item(for: id)
        let history = MeterHistory.item(for: id)
        func bookmark(_ field: String) throws -> MeterHistory.Bookmark {
            try JSONDecoder().decode(MeterHistory.Bookmark.self, from:
                Data(#"{"address":"same-address","fields":{"room":"\#(field)"}}"#.utf8))
        }
        let first = try bookmark("1")
        let second = try bookmark("2")
        let prefs = CampusMeterPreferences(account: "card", primary: first, additional: second)
        try saved.write(JSONEncoder().encode(prefs))
        let yesterday = MeterSample.start(daysAgo: 1)
        func entry(_ meter: MeterHistory.Bookmark, _ quantity: Double, _ date: Date) -> MeterHistory {
            MeterHistory(account: "card", meter: meter, samples: [.init(date: date, quantity: quantity, balance: nil)])
        }
        try history.write(PropertyListEncoder().encode([entry(first, 10, yesterday), entry(second, 20, yesterday)]))
        try await tasks.syncMeterHistory(session, studentID: id, recordName: "student")
        #expect(store.records.count == 2)
        try history.remove()
        store.beforeReturn = {
            store.beforeReturn = {}
            try history.write(PropertyListEncoder().encode([entry(first, 9, .now)]))
        }
        try await tasks.syncMeterHistory(session, studentID: id, recordName: "student")
        let result = try MeterHistory.read(id)
        #expect(result.first { $0.meter == first }?.samples.map(\.quantity) == [10, 9])
        #expect(result.first { $0.meter == second }?.samples.map(\.quantity) == [20])
    }

    @Test func meterSyncRestoresWithoutSharingLocalIDsAndStopsOnLogout() async throws {
        let id = UUID().uuidString
        let store = MemoryRecords()
        let tasks = CloudSyncTasks(store: store, checkActive: {})
        let session = CampusCardSession(studentID: id)
        let saved = CampusMeterPreferences.item(for: id)
        let history = MeterHistory.item(for: id)
        let card = CampusCardSync(studentID: id)
        let meter = try JSONDecoder().decode(MeterHistory.Bookmark.self, from:
            Data(#"{"address":"private-address","fields":{"room":"private-room"}}"#.utf8))
        let preference = CampusMeterPreferences(account: "private-card", primary: meter)
        let sample = MeterSample(date: .now, quantity: 10, balance: 25, measuredBalance: true)
        let local = MeterHistory(account: preference.account, meter: meter, samples: [sample], reminderID: "meter." + id)
        defer {
            session.close()
            local.reminder?.disable()
            try? card.clearMeters()
        }
        func sync() async throws {
            try await tasks.syncMeterHistory(session, studentID: id, recordName: "student")
        }
        try saved.write(JSONEncoder().encode(preference))
        try history.write(PropertyListEncoder().encode([local]))
        local.reminder?.apply(.init(value: true, modifiedAt: sample.date))
        try await sync()
        #expect(store.records.count == 1)
        let encoded = try #require(store.records.values.first)
        let text = String(decoding: encoded, as: UTF8.self)
        #expect(!text.contains("private-") && !text.contains(id))
        try history.remove()
        try await sync()
        let restored = try #require(try MeterHistory.read(id).first)
        #expect(restored.samples == [sample])
        #expect(restored.reminderID != local.reminderID)
        #expect(restored.reminder?.enabled == true)
        restored.reminder?.apply(.init(value: false, modifiedAt: sample.date.addingTimeInterval(1)))
        try await sync()
        let changed = try JSONDecoder().decode(CloudMeterHistory.self, from: try #require(store.records.values.first))
        #expect(changed.reminder?.value == false)
        restored.reminder?.disable()
        try history.remove()
        card.explicitlySignedOut = true
        try await sync()
        #expect(try MeterHistory.read(id).isEmpty)
        card.explicitlySignedOut = false
        store.beforeReturn = { session.close() }
        await #expect(throws: CancellationError.self) { try await sync() }
        #expect(try MeterHistory.read(id).isEmpty)
    }
}
