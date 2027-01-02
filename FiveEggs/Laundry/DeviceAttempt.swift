import CryptoKit
import SwiftUI

/// One local, non-synchronizing Keychain slot per service account and resource.
/// A read or write failure must stop a new charge, never imply an empty slot.
@MainActor
struct DeviceAttempt {
    enum Kind: String, Codable {
        case washer, shower, drinking, dispenser, smartOrder, bluetooth, wallet, settlement
    }

    struct Record: Codable, Equatable, Identifiable {
        let id: UUID
        let started: Date
        let kind: Kind
        let mode: String?
        var order: String?
        var status: Int?

        var mayReview: Bool { order == nil && kind != .wallet && kind != .settlement }
    }

    enum Failure: Error { case pending, changed, unavailable }
    private let item: LearningItem
    private let kind: Kind
    private static var inFlight = Set<UUID>()

    init(storage: LaundryAccountStorage, owner: String, kind: Kind, resource: String) throws {
        guard !owner.isEmpty, !resource.isEmpty else { throw Failure.unavailable }
        let key = try JSONEncoder().encode([storage.recordName, owner, kind.rawValue, resource])
        item = LearningItem(service: "device.pending.v1", studentID: Self.digest(key), cloud: false)
        self.kind = kind
    }

    // Some providers only expose an opaque credential. Never store it in a recovery record.
    static func scope(_ credential: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return digest(try encoder.encode(credential))
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func read() throws -> Record? {
        guard let data = try item.read() else { return nil }
        let record = try JSONDecoder().decode(Record.self, from: data)
        guard record.kind == kind else { throw Failure.changed }
        return record
    }

    func begin(mode: String? = nil, now: Date = .now) throws -> Record {
        try Task.checkCancellation()
        guard try read() == nil else { throw Failure.pending }
        let record = Record(id: UUID(), started: now, kind: kind, mode: mode)
        try item.write(JSONEncoder().encode(record))
        Self.inFlight.insert(record.id)
        return record
    }

    func finishRequest(_ record: Record) { Self.inFlight.remove(record.id) }

    func attach(_ order: String, to record: Record, status: Int? = nil) throws {
        guard !order.isEmpty, var current = try read(), current.id == record.id,
              current.order == nil || current.order == order else { throw Failure.changed }
        current.order = order
        if current.status != 3, let status { current.status = status }
        try item.write(JSONEncoder().encode(current))
    }

    func resolve(_ record: Record) throws {
        guard try read()?.id == record.id else { throw Failure.changed }
        try item.remove()
    }

    func releaseAfterReview(_ record: Record) throws {
        guard record.mayReview, !Self.inFlight.contains(record.id),
              try read() == record else { throw Failure.changed }
        try resolve(record)
    }
}

struct DeviceAttemptWarning: View {
    let record: DeviceAttempt.Record
    let review: () throws -> Void
    @State private var failed = false

    var body: some View {
        Label("上次操作尚未确认，再次操作可能重复扣费。", systemImage: "exclamationmark.triangle")
            .font(.subheadline).foregroundStyle(.orange)
        if record.mayReview {
            Button("我已了解风险，继续操作") {
                do { try review() } catch { failed = true }
            }
            if failed { Text("操作状态已变化，请刷新后重试。").font(.footnote) }
        }
    }
}
