import CryptoKit
import Foundation
import WUSTFoundation

// WF's pending task is read-only. Store only the display fields in a device-local file.
nonisolated struct WeLearnTaskRow: Codable, Sendable, Identifiable, Equatable {
    let id: String
    let courseName: String
    let title: String
    let kind: String
    let deadline: Date?

    init(_ row: WeLearnPendingTask) {
        id = row.id
        courseName = row.courseName
        title = row.title
        kind = row.kind
        deadline = row.deadline
    }
}

typealias WeLearnTaskCache = LearningTaskCache<WeLearnTaskRow, WeLearnSessionSnapshot>
typealias PTATaskCache = LearningTaskCache<PTATask, PTASessionSnapshot>

nonisolated struct LearningTaskCache<Row: Codable & Sendable, Snapshot: Codable & Sendable> {
    struct Entry: Codable {
        let rows: [Row]
        let fetchedAt: Date
        let account: String
        let sessionDigest: Data?
    }

    private let identity: Data
    private let file: URL

    init(studentID: String) where Row == PTATask, Snapshot == PTASessionSnapshot {
        self.init(studentID: studentID, service: "pta")
    }

    init(studentID: String) where Row == WeLearnTaskRow, Snapshot == WeLearnSessionSnapshot {
        self.init(studentID: studentID, service: "welearn")
    }

    private init(studentID: String, service: String) {
        identity = Data("\(service).tasks.\(studentID)".utf8)
        let hash = SHA256.hash(data: identity).map { String(format: "%02x", $0) }.joined()
        file = URL.cachesDirectory.appending(path: "\(service)-\(hash)")
    }

    // Official web and Apple sign-ins can share a campus ID without exposing a login name.
    private func digest(_ snapshot: Snapshot?) throws -> Data? {
        guard let snapshot else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return Data(SHA256.hash(data: try encoder.encode(snapshot)))
    }

    func read(session: Snapshot?) throws -> Entry? {
        let data = try AccountDataVault.open(Data(contentsOf: file), authenticating: identity)
        let entry = try JSONDecoder().decode(Entry.self, from: data)
        if let session, try digest(session) != entry.sessionDigest { return nil }
        return entry
    }

    // A successful renewal can rotate cookies without changing the task owner.
    // Apple has no login name, so only a confirmed continuation can retain its rows.
    func renew(from previous: Snapshot?, to snapshot: Snapshot, account: String) throws {
        guard FileManager.default.fileExists(atPath: file.path),
              let entry = try read(session: previous), entry.account == account,
              !account.isEmpty || previous != nil else { return }
        try write(entry.rows, at: entry.fetchedAt, account: account, session: snapshot)
    }

    @discardableResult
    func write(_ rows: [Row], at date: Date, account: String, session: Snapshot?) throws -> Entry {
        let entry = Entry(rows: rows, fetchedAt: date, account: account, sessionDigest: try digest(session))
        let sealed = try AccountDataVault.seal(JSONEncoder().encode(entry), authenticating: identity)
        try sealed.write(to: file, options: .atomic)
        return entry
    }

    func clear() throws {
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }
}
