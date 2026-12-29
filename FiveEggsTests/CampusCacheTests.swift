import CryptoKit
import Foundation
import Testing
@testable import FiveEggs

nonisolated private struct CachePayload: Codable, Equatable, Sendable {
    let value: String
}

nonisolated private struct CacheQuery: Codable, Equatable, Sendable {
    let termID: String
    let page: Int
}

nonisolated struct CampusCacheTests {
    private typealias Entry = CampusCache.Export.Entry

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "CampusCacheTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func payload(_ value: String, modifiedAt: Date = .now) -> Entry {
        Entry(data: try! JSONEncoder().encode(CachePayload(value: value)), modifiedAt: modifiedAt)
    }

    /// The on-disk path `read`/`write` use for a key+query pair. Imports address entries by this
    /// relative path, so a test that imports into an existing key must build it the same way.
    private func relativePath(key: String, query: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let queryDigest = SHA256.hash(data: try encoder.encode(query)).map { String(format: "%02x", $0) }.joined()
        let keyDigest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return "\(keyDigest)/\(queryDigest).cache"
    }

    @Test(arguments: [UInt64(0), UInt64(1)])
    func failedBatchKeepsOldFilesAndEpoch(epoch: UInt64) async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CampusCache(studentID: "atomic", root: root)
        let old = CachePayload(value: "old")
        #expect(await cache.write(old, key: "key", query: true))
        let state = await cache.state()
        let path = try relativePath(key: "key", query: true)
        let next = payload("new", modifiedAt: .distantFuture)
        // Exceed NAME_MAX to force a real filesystem error during staging.
        let badPath = "test/" + String(repeating: "a", count: 300) + ".cache"
        let batch = CampusCache.Export(entries: [path: next, badPath: next], exportedAt: .now, epoch: epoch)
        await #expect(throws: (any Error).self) {
            try await cache.importFromSync(batch, expected: state)
        }
        #expect(await cache.state() == state)
        let reopened = CampusCache(studentID: "atomic", root: root)
        #expect(await reopened.read(CachePayload.self, key: "key", query: true) == old)
        #expect(await reopened.exportForSync()?.epoch == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 1)
    }

    @Test func reexportDoesNotChangeCloudVersionOrMaskRealEdits() throws {
        let before = Date(timeIntervalSinceReferenceDate: 100)
        let after = before.addingTimeInterval(10)
        let entry = payload("same", modifiedAt: before)
        let remote = CloudTimetable(caches: .init(
            value: .init(entries: ["a": entry], exportedAt: before, epoch: 1), modifiedAt: before))
        var local = CloudTimetable(caches: .init(
            value: .init(entries: ["a": entry], exportedAt: after, epoch: 1), modifiedAt: after))
        #expect(local.merging(cloud: remote) == remote)
        let changed = payload("changed", modifiedAt: after)
        local.caches = .init(value: .init(entries: ["a": changed], exportedAt: after, epoch: 1), modifiedAt: after)
        #expect(local.merging(cloud: remote).caches?.value.entries["a"] == changed)
        var cleared = remote
        try cleared.applyCacheClear(UUID(), localEpoch: 1)
        #expect(local.merging(cloud: cleared) == cleared)
    }

    @Test func roundTripPreservesEncryptionPathsAndAccountIsolation() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = CampusCache(studentID: "student-a", root: root)
        let second = CampusCache(studentID: "student-b", root: root)
        let query = CacheQuery(termID: "2026-2027-1", page: 2)
        let otherQuery = CacheQuery(termID: "2026-2027-2", page: 2)
        let modified = Date(timeIntervalSinceReferenceDate: 1234.567)

        await first.write(CachePayload(value: "a-one"), key: "grades.results", query: query, modifiedAt: modified)
        await first.write(CachePayload(value: "a-two"), key: "grades.results", query: otherQuery)
        await second.write(CachePayload(value: "b-one"), key: "grades.results", query: query)

        #expect(await first.read(CachePayload.self, key: "grades.results", query: query) == CachePayload(value: "a-one"))
        #expect(await first.read(CachePayload.self, key: "grades.results", query: otherQuery) == CachePayload(value: "a-two"))
        #expect(await second.read(CachePayload.self, key: "grades.results", query: query) == CachePayload(value: "b-one"))
        #expect(abs(((await first.modificationDate(key: "grades.results", query: query)) ?? .distantPast).timeIntervalSince(modified)) < 0.002)

        let exported = try #require(await first.exportForSync())
        #expect(exported.entries.count == 2)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let queryDigest = SHA256.hash(data: try encoder.encode(query)).map { String(format: "%02x", $0) }.joined()
        let keyDigest = SHA256.hash(data: Data("grades.results".utf8)).map { String(format: "%02x", $0) }.joined()
        let relative = "\(keyDigest)/\(queryDigest).cache"
        let plaintext = try #require(exported.entries[relative]?.data)
        #expect(try JSONDecoder().decode(CachePayload.self, from: plaintext) == CachePayload(value: "a-one"))
        let studentDigest = SHA256.hash(data: Data("student-a".utf8)).map { String(format: "%02x", $0) }.joined()
        let ciphertext = try Data(contentsOf: root.appending(path: studentDigest).appending(path: relative))
        #expect(ciphertext != plaintext && ciphertext.count > plaintext.count)
        #expect(try JSONDecoder().decode(CampusCache.Export.self, from: JSONEncoder().encode(exported)) == exported)
    }

    @Test func exportIsReusedUntilWriteImportOrClear() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CampusCache(studentID: "student-a", root: root)
        #expect(await cache.exportForSync() == nil)
        #expect(await cache.exportForSync() == nil)

        await cache.write(CachePayload(value: "one"), key: "key", query: "query")
        let first = try #require(await cache.exportForSync())
        #expect(try #require(await cache.exportForSync()) == first)

        await cache.write(CachePayload(value: "two"), key: "key", query: "query")
        let second = try #require(await cache.exportForSync())
        #expect(second.exportedAt >= first.exportedAt)
        #expect(try JSONDecoder().decode(CachePayload.self, from: #require(second.entries.values.first).data) == CachePayload(value: "two"))

        var incoming = second
        incoming.entries["other/path.cache"] = payload("remote")
        try await cache.importFromSync(incoming)
        #expect(await cache.read(CachePayload.self, key: "other", query: true) == nil)
        #expect(await cache.exportForSync()?.entries.count == 2)

        let generation = CampusCache.generation
        try await cache.clear()
        #expect(CampusCache.generation > generation)
        #expect(await cache.exportForSync() == nil)
        #expect(await cache.latestWriteDate() == nil)
    }

    @Test func incompleteExportRetriesAndChangedFilesAreRechecked() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CampusCache(studentID: "retry", root: root)
        var storage = CampusCacheStorage(studentID: "retry", root: root)
        let file = try storage.location(key: "grades", query: true)
        let path = try relativePath(key: "grades", query: true)
        #expect(await cache.write(CachePayload(value: "first"), key: "grades", query: true))
        let original = try Data(contentsOf: file)
        // Simulate an unreadable file without going through the cache actor, so
        // recovery cannot depend on an intervening write advancing its revision.
        try Data("unreadable".utf8).write(to: file)
        #expect(await cache.exportForSync() == nil)
        let undated = payload("stale", modifiedAt: .distantPast)
        try await cache.importFromSync(.init(entries: [path: undated], exportedAt: .now))
        #expect(try Data(contentsOf: file) == Data("unreadable".utf8))
        try original.write(to: file)
        let restored = try #require(await cache.exportForSync())
        #expect(restored.entries.count == 1)
        let before = await cache.state()
        try await cache.importFromSync(restored)
        #expect(await cache.state() == before)

        let later = restored.exportedAt.addingTimeInterval(60)
        let edited = storage.write(CachePayload(value: "edited"), key: "grades", query: true, modifiedAt: later)
        #expect(edited)
        let stale = payload("remote", modifiedAt: later.addingTimeInterval(-1))
        try await cache.importFromSync(.init(entries: [path: stale], exportedAt: later))
        #expect(await cache.read(CachePayload.self, key: "grades", query: true)?.value == "edited")
        let refreshed = try #require(await cache.exportForSync()?.entries[path])
        #expect(try JSONDecoder().decode(CachePayload.self, from: refreshed.data).value == "edited")
    }

    @Test func newerRemoteEntryReplacesAnOlderLocalOne() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CampusCache(studentID: "merge-test", root: root)
        let query = CacheQuery(termID: "2026-2027-1", page: 1)
        let path = try relativePath(key: "grades.results", query: query)
        let older = Date(timeIntervalSinceReferenceDate: 1_000)
        let newer = older.addingTimeInterval(60)
        await cache.write(CachePayload(value: "local-90"), key: "grades.results", query: query, modifiedAt: older)

        // The old import skipped any path that already existed, so the stale local copy won.
        // Now the newer remote version replaces it and both devices converge on 95.
        try await cache.importFromSync(CampusCache.Export(entries: [path: payload("remote-95", modifiedAt: newer)],
                                                      exportedAt: newer))
        #expect(await cache.read(CachePayload.self, key: "grades.results", query: query) == CachePayload(value: "remote-95"))

        // An older remote copy must never overwrite a newer local one.
        let evenOlder = older.addingTimeInterval(-60)
        try await cache.importFromSync(CampusCache.Export(entries: [path: payload("remote-70", modifiedAt: evenOlder)],
                                                      exportedAt: evenOlder))
        #expect(await cache.read(CachePayload.self, key: "grades.results", query: query) == CachePayload(value: "remote-95"))
    }

    @Test func legacyCloudExportOnlyFillsMissingEntries() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CampusCache(studentID: "legacy-test", root: root)
        let query = CacheQuery(termID: "2026-2027-1", page: 1)
        let path = try relativePath(key: "grades.results", query: query)
        let dated = Date(timeIntervalSinceReferenceDate: 5_000)
        await cache.write(CachePayload(value: "fresh"), key: "grades.results", query: query, modifiedAt: dated)

        // A v1 cloud record: `entries` was a bare `[path: plaintext]` map with no per-entry dates.
        let legacy = try JSONEncoder().encode(CampusCache.Export(
            entries: [path: payload("undated", modifiedAt: .distantPast)],
            exportedAt: dated.addingTimeInterval(10)
        ))
        let decoded = try JSONDecoder().decode(CampusCache.Export.self, from: legacy)
        // Without a trustworthy date it decodes as distant-past, so it can only fill gaps.
        #expect(decoded.entries[path]?.modifiedAt == .distantPast)
        try await cache.importFromSync(decoded)
        #expect(await cache.read(CachePayload.self, key: "grades.results", query: query) == CachePayload(value: "fresh"))
    }

    @Test func clearingKeepsOutEntriesTheUserAlreadyDeleted() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CampusCache(studentID: "clear-test", root: root)
        let query = CacheQuery(termID: "2026-2027-1", page: 1)
        let path = try relativePath(key: "grades.results", query: query)
        await cache.write(CachePayload(value: "old"), key: "grades.results", query: query)
        try await cache.clear()
        #expect(await cache.read(CachePayload.self, key: "grades.results", query: query) == nil)

        // An offline device still holding the pre-clear copy must not bring it back.
        let before = Date.now.addingTimeInterval(-5)
        try await cache.importFromSync(CampusCache.Export(entries: [path: payload("old", modifiedAt: before)],
                                                      exportedAt: before))
        #expect(await cache.read(CachePayload.self, key: "grades.results", query: query) == nil)

        // Data fetched on another device after the clear is newer and syncs normally.
        let after = Date.now.addingTimeInterval(5)
        try await cache.importFromSync(CampusCache.Export(entries: [path: payload("new", modifiedAt: after)],
                                                      exportedAt: after))
        #expect(await cache.read(CachePayload.self, key: "grades.results", query: query) == CachePayload(value: "new"))

        // An explicit restore lifts the marker, so a path this device is missing can be pulled
        // back from the cloud even though its data predates the clear.
        try await cache.restoreFromCloud()
        let otherQuery = CacheQuery(termID: "2026-2027-2", page: 1)
        let otherPath = try relativePath(key: "grades.results", query: otherQuery)
        try await cache.importFromSync(CampusCache.Export(entries: [otherPath: payload("restored", modifiedAt: before)],
                                                      exportedAt: before))
        #expect(await cache.read(CachePayload.self, key: "grades.results", query: otherQuery) == CachePayload(value: "restored"))
    }

    @Test func writeIsRefusedWhenTheCacheWasClearedMidRequest() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CampusCache(studentID: "token-test", root: root)
        let query = CacheQuery(termID: "2026-2027-1", page: 1)
        // The request captured its token, then the user cleared the cache before the response arrived.
        let token = await cache.state()
        try await cache.clear()
        let written = await cache.write(CachePayload(value: "stale"), key: "grades.results", query: query, expected: token)
        #expect(!written)
        #expect(await cache.read(CachePayload.self, key: "grades.results", query: query) == nil)
        // A fresh token after the clear writes normally.
        let fresh = await cache.state()
        #expect(await cache.write(CachePayload(value: "fresh"), key: "grades.results", query: query, expected: fresh))
    }

    @Test func syncedClearStopsAnOfflineDeviceAndInvalidatesItsInFlightWrites() async throws {
        let phoneRoot = try makeRoot()
        let macRoot = try makeRoot()
        defer {
            try? FileManager.default.removeItem(at: phoneRoot)
            try? FileManager.default.removeItem(at: macRoot)
        }
        let query = CacheQuery(termID: "2026-2027-1", page: 1)
        let phone = CampusCache(studentID: "shared-account", root: phoneRoot)
        let mac = CampusCache(studentID: "shared-account", root: macRoot)
        await phone.write(CachePayload(value: "shared-90"), key: "grades.results", query: query)
        let shared = try #require(await phone.exportForSync())
        try await mac.importFromSync(shared)
        let inFlight = await mac.state()
        #expect(await mac.read(CachePayload.self, key: "grades.results", query: query) == CachePayload(value: "shared-90"))

        try await phone.clearAllSynced()
        let reopened = CampusCache(studentID: "shared-account", root: phoneRoot)
        let state = await reopened.state()
        let pending = try #require(try await reopened.syncMetadata(expected: state).pendingClear)
        var cloud = CloudTimetable(caches: .init(value: shared, modifiedAt: shared.exportedAt))
        try cloud.applyCacheClear(pending, localEpoch: shared.epoch)
        let afterClear = try #require(cloud.caches?.value)
        #expect(afterClear.epoch == shared.epoch + 1)
        #expect(afterClear.entries.isEmpty)
        try await reopened.importFromSync(afterClear, expected: state, acknowledgedClear: pending)
        let acknowledged = try await reopened.syncMetadata(expected: reopened.state())
        #expect(acknowledged.pendingClear == nil)

        try await mac.importFromSync(afterClear, expected: inFlight)
        #expect(await mac.read(CachePayload.self, key: "grades.results", query: query) == nil)
        #expect(await mac.exportForSync()?.entries.isEmpty == true)
        #expect(await !mac.write(CachePayload(value: "stale"), key: "grades.results", query: query, expected: inFlight))
        await #expect(throws: CancellationError.self) {
            try await mac.importFromSync(shared, expected: inFlight)
        }

        let after = Date.now.addingTimeInterval(5)
        await reopened.write(CachePayload(value: "fresh-95"), key: "grades.results", query: query, modifiedAt: after)
        let newer = try #require(await reopened.exportForSync())
        try await mac.importFromSync(newer)
        #expect(await mac.read(CachePayload.self, key: "grades.results", query: query) == CachePayload(value: "fresh-95"))
    }

    @Test func timetableEntriesStayOutOfGeneralCacheAndRespectLocalClear() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CampusCache(studentID: "timetable-only", root: root)
        let date = Date.now.addingTimeInterval(-120)
        await cache.write(CachePayload(value: "term"), key: "timetable.terms", query: true, modifiedAt: date)
        #expect(await cache.exportForSync() == nil)
        let path = try relativePath(key: "timetable.terms", query: true)
        let legacy = CampusCache.Export(entries: [path: payload("legacy", modifiedAt: date)], exportedAt: date)
        try await cache.clear()
        let token = await cache.state()
        try await cache.importFromSync(legacy, expected: token)
        let wrote = try await cache.writeFromSync(CachePayload(value: "term"), key: "timetable.terms", query: true,
                                                   modifiedAt: date, expected: token)
        #expect(!wrote)
        #expect(await cache.read(CachePayload.self, key: "timetable.terms", query: true) == nil)
    }

    @Test func aDeviceAheadOfTheCloudNeverUploadsItsDeletedGeneration() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CampusCache(studentID: "ahead-test", root: root)
        let query = CacheQuery(termID: "2026-2027-1", page: 1)
        let path = try relativePath(key: "grades.results", query: query)
        await cache.write(CachePayload(value: "local"), key: "grades.results", query: query)
        try await cache.clearAllSynced()

        // A cloud record still on the old epoch is a deleted generation, not something to import.
        let stale = CampusCache.Export(entries: [path: payload("stale", modifiedAt: .now)], exportedAt: .now, epoch: 0)
        try await cache.importFromSync(stale)
        #expect(await cache.read(CachePayload.self, key: "grades.results", query: query) == nil)
    }

    @Test func mergingKeepsTheHigherEpochAndDropsTheDeletedGeneration() {
        let old = CampusCache.Export(entries: ["a": payload("old", modifiedAt: .now)], exportedAt: .now, epoch: 1)
        let new = CampusCache.Export(entries: ["b": payload("new", modifiedAt: .now)], exportedAt: .now, epoch: 2)
        // Whichever side holds the higher epoch wins whole; the older generation is not merged back.
        #expect(new.merging(old).entries.keys.sorted() == ["b"])
        #expect(new.merging(old).epoch == 2)
        #expect(old.merging(new).entries.keys.sorted() == ["b"])
        #expect(old.merging(new).epoch == 2)
        // Same epoch still merges per entry.
        let same = CampusCache.Export(entries: ["a": payload("newer", modifiedAt: .now.addingTimeInterval(1))],
                                      exportedAt: .now, epoch: 1)
        #expect(old.merging(same).entries.keys.sorted() == ["a"])
        #expect(old.merging(same).entries["a"]?.data == same.entries["a"]?.data)
    }
}
