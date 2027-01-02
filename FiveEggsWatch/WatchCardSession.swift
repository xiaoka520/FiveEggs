import Foundation
import WatchConnectivity
import WUSTFoundation

@MainActor
enum WatchCardSession {
    private static let phone = WCSession.default

    static func fetch(_ snapshot: WatchSnapshot, grant: WatchSnapshot.CardAccess, manual: Bool, previous: WatchCardReading?) async throws -> WatchCardReading {
        if phone.isReachable { return try await viaPhone(grant) }
        guard manual else { throw CancellationError() }
        do {
            try check(snapshot, grant)
            let accounts = try CampusCardCredential.item(for: "", cloud: true).matchingAccounts()
            for student in accounts {
                let item = CampusCardCredential.item(for: student, cloud: true)
                guard let bytes = try item.read(),
                      let saved = try? JSONDecoder().decode(CampusCardCredential.self, from: bytes),
                      saved.watchGrant(studentID: student).binding == grant.binding,
                      (saved.modifiedAt ?? .distantPast) >= grant.modifiedAt else { continue }
                let client = saved.snapshot.map { CampusCardClient(snapshot: $0) }
                if let client {
                    do { return try await read(client, grant: grant, previous: previous) }
                    catch where WUSTOperation.cardQuery.failure(for: error).code == .accessExpired {
                        // Only explicit session expiry allows rotation.
                    }
                }
                let renewed = try await replace(client, saved: saved, item: item, snapshot: snapshot, grant: grant)
                return try await read(renewed, grant: grant, previous: previous)
            }
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            if phone.isReachable { return try await viaPhone(grant) }
            throw error
        }
    }

    private static func viaPhone(_ grant: WatchSnapshot.CardAccess) async throws -> WatchCardReading {
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            phone.sendMessageData(grant.binding, replyHandler: { continuation.resume(returning: $0) },
                                  errorHandler: { continuation.resume(throwing: $0) })
        }
        let result = try JSONDecoder().decode(WatchCardReading.self, from: data)
        guard result.binding == grant.binding else { throw CancellationError() }
        return result
    }

    private static func check(_ snapshot: WatchSnapshot, _ grant: WatchSnapshot.CardAccess) throws {
        try Task.checkCancellation()
        guard phone.activationState == .activated, !phone.isReachable,
              snapshot.permitsCardRead(grant, pending: phone.hasContentPending,
                  context: phone.receivedApplicationContext[WatchSnapshot.contextKey] as? Data) else {
            throw CancellationError()
        }
    }

    private static func replace(_ client: CampusCardClient?, saved: CampusCardCredential, item: LearningItem,
                                snapshot: WatchSnapshot, grant: WatchSnapshot.CardAccess) async throws -> CampusCardClient {
        var record = saved
        func verify() throws {
            try Task.checkCancellation()
            guard let data = try item.read() else { throw CancellationError() }
            let current = try JSONDecoder().decode(CampusCardCredential.self, from: data)
            guard current.account == record.account, current.revision == record.revision,
                  current.modifiedAt == record.modifiedAt else { throw CancellationError() }
        }
        func persist() throws {
            try verify()
            record.modifiedAt = .now
            record.revision = UUID()
            try item.write(JSONEncoder().encode(record), updateOnly: true)
        }

        try check(snapshot, grant)
        try verify()
        func renew() async throws -> CampusCardClient? {
            guard let client else { return nil }
            do { return try await client.renewed() }
            catch let failure as WUSTFailure where failure.code == .noRefresh || failure.code == .refreshRejected {
                return nil
            }
        }
        let next: CampusCardClient
        if let renewed = try await renew() {
            next = renewed
        } else {
            try check(snapshot, grant)
            try verify()
            guard CampusCardLogin.isValidPassword(record.password) else { throw CancellationError() }
            guard record.reserve(at: .now) != nil else { throw CancellationError() }
            let challenge = try await CampusCardLogin.challenge()
            let code = try await challenge.recognizedCaptcha()
            try check(snapshot, grant)
            try persist()
            next = try await challenge.login(account: record.account, password: record.password, captcha: code)
        }
        // Preserve a completed rotation even if the phone became reachable during the request.
        record.snapshot = next.snapshot
        record.succeeded()
        try persist()
        return next
    }

    private static func read(_ client: CampusCardClient, grant: WatchSnapshot.CardAccess, previous: WatchCardReading?) async throws -> WatchCardReading {
        let balance = try await client.fetchCardBalance().yuan
        var meters: [WatchCardReading.Meter] = []
        for bookmark in grant.meters {
            try Task.checkCancellation()
            do {
                guard let location = try await client.electricityPath(for: bookmark).last, location.isMeter else { continue }
                let meter = try await client.electricity(at: location)
                let old = previous?.meters.first { $0.bookmark == bookmark }
                let keepForecast = previous?.binding == grant.binding && (meter.quantity ?? 0) > 0
                    && (meter.quantity ?? 0) <= (old?.quantity ?? 0)
                meters.append(.init(bookmark: bookmark, quantity: meter.quantity,
                                    electricity: meter.balance ?? meter.estimatedBalance, estimated: meter.balance == nil,
                                    depletion: keepForecast ? old?.depletion : nil))
            } catch where WUSTOperation.cardQuery.failure(for: error).code == .accessExpired { throw error }
            catch { continue }
        }
        try Task.checkCancellation()
        return WatchCardReading(binding: grant.binding, balance: balance, meters: meters, date: .now)
    }
}
