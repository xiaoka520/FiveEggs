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
        #expect(Set(store.records.keys) == ["recent-account-v1", "test-laundry-v2"])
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
