import Foundation
import Observation
import OSLog
import WUSTFoundation

extension LaundryOrderSnapshot {
    var estimatedEnd: Date? {
        remainingSeconds.map { observedAt.addingTimeInterval(Double($0)) }
    }
}

@Observable
final class LaundrySession {
    private(set) var credential: LaundryCredential?
    private(set) var running: [LaundryOrderSnapshot]?
    private(set) var orderError = false
    private(set) var trackedOrderIDs: Set<String> = []
    enum WasherCheckout {
        case awaitingOrder
        case created(String, status: Int? = nil)
    }

    private var washerCheckouts: [String: [String: WasherCheckout]] = [:]
    private var checkingOrders = false
    private var monitors: [String: LaundryOrderMonitor] = [:]
    private let legacyCacheKey = "encryptedLaundryCredential"
    private let stateKey = "laundryCredentialState.v1"
    private let accountBinding = Data("fiveeggs.laundry.credential".utf8)
    private let logger = Logger(subsystem: "top.listfx.FiveEggs", category: "Laundry")
    private let onCredentialChange: () -> Void
    private(set) var credentialModifiedAt = Date.distantPast

    private struct StoredCredential: Codable {
        let ciphertext: Data?
        let modifiedAt: Date
    }

    init(onCredentialChange: @escaping () -> Void = {}) {
        self.onCredentialChange = onCredentialChange
    }

    func restore() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: stateKey) {
            guard let stored = try? JSONDecoder().decode(StoredCredential.self, from: data) else { return }
            if let ciphertext = stored.ciphertext {
                guard let account = openCredential(ciphertext) else { return }
                credential = account
            } else {
                credential = nil
            }
            credentialModifiedAt = stored.modifiedAt
        } else if let encrypted = defaults.data(forKey: legacyCacheKey), let account = openCredential(encrypted) {
            credential = account
            credentialModifiedAt = account.lastVerifiedAt
        }
        #if os(iOS)
        if credential != nil { trackedOrderIDs = LaundryLiveActivities.trackedOrderIDs }
        #endif
    }

    private func openCredential(_ data: Data) -> LaundryCredential? {
        guard let bytes = try? AccountDataVault.open(data, authenticating: accountBinding) else { return nil }
        return try? JSONDecoder().decode(LaundryCredential.self, from: bytes)
    }

    private func storeCredential(_ credential: LaundryCredential?, modifiedAt: Date) throws {
        let ciphertext = try credential.map {
            try AccountDataVault.seal(JSONEncoder().encode($0), authenticating: accountBinding)
        }
        let stored = StoredCredential(ciphertext: ciphertext, modifiedAt: modifiedAt)
        let defaults = UserDefaults.standard
        defaults.set(try JSONEncoder().encode(stored), forKey: stateKey)
        defaults.removeObject(forKey: legacyCacheKey)
        monitors.removeAll()
        running = nil
        orderError = false
        self.credential = credential
        credentialModifiedAt = modifiedAt
    }

    func signIn(_ credential: LaundryCredential) throws {
        let date = max(.now, credential.lastVerifiedAt, credentialModifiedAt.addingTimeInterval(0.001))
        try storeCredential(credential, modifiedAt: date)
        onCredentialChange()
    }

    func signOut(expired: Bool = false) async throws {
        let date = expired ? credentialModifiedAt : max(.now, credentialModifiedAt.addingTimeInterval(0.001))
        try storeCredential(nil, modifiedAt: date)
        onCredentialChange()
        await stopCredentialActivities()
    }

    private func expireCredential() async {
        do {
            try await signOut(expired: true)
        } catch {
            logger.error("Could not clear expired laundry credentials: \(error, privacy: .private)")
            orderError = true
        }
    }

    func applyCloudCredential(_ incoming: LaundryCredential?, modifiedAt: Date) async throws {
        guard modifiedAt > credentialModifiedAt ||
            (modifiedAt == credentialModifiedAt && credential != nil &&
                (incoming == nil || incoming?.userID != credential?.userID ||
                    incoming?.lastVerifiedAt != credential?.lastVerifiedAt)) else { return }
        try storeCredential(incoming, modifiedAt: modifiedAt)
        if incoming == nil { await stopCredentialActivities() }
    }

    private func stopCredentialActivities() async {
        #if os(iOS)
        await LaundryLiveActivities.stop()
        trackedOrderIDs = LaundryLiveActivities.trackedOrderIDs
        #endif
    }

    func refreshRunning() async {
        guard let credential, !checkingOrders else { return }
        let credentialVersion = credentialModifiedAt
        checkingOrders = true
        defer { checkingOrders = false }
        do {
            let snapshots = try await LaundryOrderService().fetchRunningWashers(credential: credential)
            guard !Task.isCancelled, credentialModifiedAt == credentialVersion,
                  self.credential?.userID == credential.userID else { return }
            running = snapshots
            orderError = false
            #if os(iOS)
            await LaundryLiveActivities.reconcile(snapshots)
            if LaundryLiveActivities.autoStart {
                for snapshot in snapshots where snapshot.order.isRunningWasher {
                    try? await LaundryLiveActivities.start(snapshot)
                }
                await LaundryLiveActivities.reconcile(snapshots)
            }
            trackedOrderIDs = LaundryLiveActivities.trackedOrderIDs
            #endif
        } catch LaundryAuthError.loginRequired {
            guard !Task.isCancelled, credentialModifiedAt == credentialVersion,
                  self.credential?.userID == credential.userID else { return }
            await expireCredential()
        } catch {
            if !Task.isCancelled, credentialModifiedAt == credentialVersion {
                orderError = true
            }
        }
    }

    #if os(iOS)
    var watchActivities: [WatchSnapshot.Washer]? {
        LaundryLiveActivities.watchTimers(for: trackedOrderIDs)
    }

    func startActivity(_ snapshot: LaundryOrderSnapshot) async throws {
        guard let credential else { return }
        do {
            try await LaundryLiveActivities.start(snapshot)
        } catch {
            LaundryDiagnostics.failure("washer timer start", error)
            throw error
        }
        monitors[snapshot.order.id] = LaundryOrderMonitor(orderID: snapshot.order.id, credential: credential, initialSnapshot: snapshot)
        trackedOrderIDs = LaundryLiveActivities.trackedOrderIDs
    }

    func stopActivity(_ id: String) async {
        await LaundryLiveActivities.stop(id)
        monitors.removeValue(forKey: id)
        trackedOrderIDs = LaundryLiveActivities.trackedOrderIDs
    }

    func maintainActivities() async {
        while !Task.isCancelled, credential != nil, !trackedOrderIDs.isEmpty {
            await refreshTrackedOrders()
            let delay = LaundryLiveActivities.nextForegroundCheck(for: trackedOrderIDs)
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
        }
    }

    func refreshTrackedOrders() async {
        guard let credential, !checkingOrders else { return }
        checkingOrders = true
        defer { checkingOrders = false }
        for id in trackedOrderIDs {
            guard !Task.isCancelled, self.credential?.firstVerifiedAt == credential.firstVerifiedAt else { return }
            let monitor = monitors[id] ?? LaundryOrderMonitor(orderID: id, credential: credential)
            monitors[id] = monitor
            do {
                let snapshot = try await authorized { _ in try await monitor.currentSnapshot() }
                guard !Task.isCancelled, self.credential?.firstVerifiedAt == credential.firstVerifiedAt,
                      trackedOrderIDs.contains(id) else { continue }
                if let index = running?.firstIndex(where: { $0.order.id == id }) {
                    if snapshot.order.isRunningWasher { running?[index] = snapshot }
                    else { running?.remove(at: index) }
                }
                if snapshot.order.isRunningWasher {
                    await LaundryLiveActivities.reconcile([snapshot], only: id)
                } else if snapshot.order.orderStatus == 3 {
                    await LaundryLiveActivities.reconcile([], only: id)
                }
            } catch {
                if !Task.isCancelled { LaundryDiagnostics.failure("washer timer refresh", error) }
                continue
            }
        }
        trackedOrderIDs = LaundryLiveActivities.trackedOrderIDs
    }
    #endif
}

extension LaundrySession {
    func authorized<T>(_ operation: (LaundryCredential) async throws -> T) async throws -> T {
        guard let credential else { throw LaundryAuthError.loginRequired }
        let credentialVersion = credentialModifiedAt
        do { return try await operation(credential) }
        catch LaundryAuthError.loginRequired {
            if !Task.isCancelled, credentialModifiedAt == credentialVersion,
               self.credential?.userID == credential.userID {
                await expireCredential()
            }
            throw LaundryAuthError.loginRequired
        }
    }
}

extension LaundrySession {
    func washerCheckout(for goodsID: String) -> WasherCheckout? {
        guard let userID = credential?.userID else { return nil }
        return washerCheckouts[userID]?[goodsID]
    }

    func createWasherCheckout(goodsID: String, skuID: String) async throws {
        try Task.checkCancellation()
        guard let userID = credential?.userID else { throw LaundryAuthError.loginRequired }
        guard washerCheckout(for: goodsID) == nil else { return }
        washerCheckouts[userID, default: [:]][goodsID] = .awaitingOrder
        do {
            let trade = try await authorized {
                try await LaundryDeviceStartService().createTrade(goodsID: goodsID, modeID: skuID, credential: $0)
            }
            washerCheckouts[userID, default: [:]][goodsID] = .created(trade.orderID)
        } catch LaundryAuthError.loginRequired {
            washerCheckouts[userID]?[goodsID] = nil
            throw LaundryAuthError.loginRequired
        }
    }

    func recordWasherPayment(orderID: String, status: Int) {
        guard let userID = credential?.userID,
              let entry = washerCheckouts[userID]?.first(where: {
                  if case .created(let id, let previous) = $0.value { return id == orderID && previous != 3 }
                  return false
              }) else { return }
        washerCheckouts[userID]?[entry.key] = .created(orderID, status: status)
    }

    func scanDevice(_ code: LaundryQRCode) async throws -> LaundryScanDevice {
        let options = try await authorized { credential in
            let options = try await LaundryDeviceStartService().fetchOptions(qrCode: code, credential: credential)
            try Task.checkCancellation()
            guard self.credential?.firstVerifiedAt == credential.firstVerifiedAt,
                  self.credential?.userID == credential.userID else { throw CancellationError() }
            return options
        }
        let device = LaundryScanDevice(options: options)
        // Keep the paid receipt visible until a fresh scan of this washer.
        if device.isWasher, let goodsID = device.goodsID, let userID = credential?.userID,
           case .created(_, 3) = washerCheckout(for: goodsID) {
            washerCheckouts[userID]?[goodsID] = nil
        }
        return device
    }
}
