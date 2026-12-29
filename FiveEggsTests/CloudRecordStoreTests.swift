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
        let ujing = CloudSyncTasks.DeviceSnapshot<UJingCredential>(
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
