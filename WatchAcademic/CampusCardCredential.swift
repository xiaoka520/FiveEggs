import Foundation
import WUSTFoundation

/// Keep login, rotating token pair and retry window together, including during Keychain migration.
struct CampusCardCredential: Codable {
    let account: String
    let password: String
    var snapshot: CampusCardSessionSnapshot?
    var revision: UUID?
    var modifiedAt: Date?
    private(set) var pendingRetry = false
    private(set) var lastRetry: Date?

    static func item(for studentID: String, cloud: Bool = false) -> LearningItem {
        LearningItem(service: "campusCard.renewal", studentID: studentID, cloud: cloud)
    }

    // Reserve before sending so relaunching during an attempt cannot reset the limit.
    enum Attempt { case initial, retry }

    mutating func reserve(at now: Date) -> Attempt? {
        if let lastRetry, now.timeIntervalSince(lastRetry) >= 30 * 60 {
            self.lastRetry = nil
            pendingRetry = false
        }
        if pendingRetry {
            guard lastRetry == nil else { return nil }
            lastRetry = now
            return .retry
        }
        pendingRetry = true
        return .initial
    }

    mutating func succeeded() { pendingRetry = false }
}

extension CampusCardCredential {
    func watchGrant(studentID: String) -> WatchSnapshot.CardAccess {
        .init(binding: SchoolPasskey.watchFingerprint(studentID: studentID, id: Data(account.utf8)),
              modifiedAt: modifiedAt ?? .distantPast)
    }
}

nonisolated struct WatchCardReading: Codable, Sendable {
    let binding: Data
    let balance: Decimal?
    struct Meter: Codable, Sendable {
        let bookmark: CampusElectricityLocation.Bookmark
        let quantity: Decimal?
        let electricity: Decimal?
        let estimated: Bool
        var depletion: Date? = nil
    }
    let meters: [Meter]
    let date: Date
}

extension WatchSnapshot.CardAccess {
    // Keep WF types out of the widget targets. The phone owns both slots and their order.
    var meters: [CampusElectricityLocation.Bookmark] {
        guard let meterBookmarks,
              let decoded = try? JSONDecoder().decode([CampusElectricityLocation.Bookmark].self, from: meterBookmarks),
              decoded.count <= 2 else { return [] }
        return decoded
    }

    mutating func setMeters(_ meters: [CampusElectricityLocation.Bookmark]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        meterBookmarks = meters.isEmpty ? nil : try? encoder.encode(meters)
    }
}

extension WatchSnapshot {
    func permitsCardRead(_ grant: CardAccess, pending: Bool, context: Data?, now: Date = .now) -> Bool {
        guard !pending, content != nil, cardAccess == grant, grant.binding.count == 32,
              (0..<AcademicAccess.validity).contains(now.timeIntervalSince(sentAt)),
              let context, let phone = try? JSONDecoder().decode(Self.self, from: context) else { return false }
        return phone.content != nil && phone.sentAt == sentAt && phone.cardAccess == grant
    }
}
