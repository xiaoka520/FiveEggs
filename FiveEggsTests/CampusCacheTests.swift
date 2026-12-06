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
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "CampusCacheTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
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
        let plaintext = try #require(exported.entries[relative])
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
        #expect(try JSONDecoder().decode(CachePayload.self, from: #require(second.entries.values.first)) == CachePayload(value: "two"))

        var incoming = second
        incoming.entries["other/path.cache"] = Data("{\"value\":\"remote\"}".utf8)
        await cache.importFromSync(incoming)
        #expect(await cache.read(CachePayload.self, key: "other", query: true) == nil)
        #expect(await cache.exportForSync()?.entries.count == 2)

        let generation = CampusCache.generation
        try await cache.clear()
        #expect(CampusCache.generation > generation)
        #expect(await cache.exportForSync() == nil)
        #expect(await cache.latestWriteDate() == nil)
    }
}
