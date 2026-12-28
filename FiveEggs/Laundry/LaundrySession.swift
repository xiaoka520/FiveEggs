import Foundation
import Observation
import OSLog
import WUSTFoundation

extension LaundryOrderSnapshot {
    var estimatedEnd: Date? {
        remainingSeconds.map { observedAt.addingTimeInterval(Double($0)) }
    }
}

extension UJingOrder {
    var machineTitle: String {
        [deviceTypeName ?? String(localized: "洗衣机"), deviceNo].compactMap { $0 }.joined(separator: " ")
    }

    static func isActivity(_ id: String) -> Bool { id.hasPrefix("ujing:") }

    func activityID(version: Date) -> String {
        "ujing:\(version.timeIntervalSinceReferenceDate.bitPattern):\(id)"
    }
}

private struct LaundryCredentialStore<Credential: Codable> {
    let defaults: UserDefaults
    let stateKey: String
    let binding: Data

    private struct StoredCredential: Codable {
        let ciphertext: Data?
        let modifiedAt: Date
    }

    func read() throws -> (credential: Credential?, modifiedAt: Date)? {
        guard let data = defaults.data(forKey: stateKey) else { return nil }
        let stored = try JSONDecoder().decode(StoredCredential.self, from: data)
        return (try stored.ciphertext.map(open), stored.modifiedAt)
    }

    func open(_ data: Data) throws -> Credential {
        let bytes = try AccountDataVault.open(data, authenticating: binding)
        return try JSONDecoder().decode(Credential.self, from: bytes)
    }

    func write(_ credential: Credential?, modifiedAt: Date) throws {
        let ciphertext = try credential.map {
            try AccountDataVault.seal(JSONEncoder().encode($0), authenticating: binding)
        }
        let stored = StoredCredential(ciphertext: ciphertext, modifiedAt: modifiedAt)
        defaults.set(try JSONEncoder().encode(stored), forKey: stateKey)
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
    private let pangguaiStore: LaundryCredentialStore<LaundryCredential>
    private let ujingStore: LaundryCredentialStore<UJingCredential>
    private(set) var ujingCredential: UJingCredential? {
        didSet {
            lastUJingRooms = nil
            ujingRunning = []
            ujingOrderError = false
            ujingRequest = nil
            #if os(iOS)
            let expired = trackedOrderIDs.filter { UJingOrder.isActivity($0) }
            trackedOrderIDs.subtract(expired)
            if !expired.isEmpty {
                Task { for id in expired { await LaundryLiveActivities.stop(id) } }
            }
            #endif
        }
    }

    // 只在当前登录会话内复用上次成功结果，不保存定位坐标。
    private(set) var lastUJingRooms: (stores: [UJingStore], isNearby: Bool)?

    func rememberUJingRooms(_ stores: [UJingStore], isNearby: Bool, version: Date) {
        guard ujingCredential != nil, version == ujingModifiedAt else { return }
        lastUJingRooms = (stores, isNearby)
    }

    private(set) var ujingRunning: [UJingOrder] = []
    private(set) var ujingOrderError = false
    private var ujingRequest: UUID?
    private let ujingOrders = UJingDiscovery()
    private(set) var ujingModifiedAt = Date.distantPast
    private let logger = Logger(subsystem: "top.listfx.FiveEggs", category: "Laundry")
    private let onCredentialChange: () -> Void
    private(set) var credentialModifiedAt = Date.distantPast

    init(defaults: UserDefaults = .standard, onCredentialChange: @escaping () -> Void = {}) {
        self.onCredentialChange = onCredentialChange
        pangguaiStore = .init(defaults: defaults, stateKey: "laundryCredentialState.v1",
                              binding: Data("fiveeggs.laundry.credential".utf8))
        ujingStore = .init(defaults: defaults, stateKey: "ujingCredentialState.v1",
                           binding: Data("fiveeggs.ujing.credential".utf8))
    }

    func restore() {
        do {
            if let state = try ujingStore.read(),
               state.modifiedAt != ujingModifiedAt || (state.credential == nil) != (ujingCredential == nil) {
                ujingCredential = state.credential
                ujingModifiedAt = state.modifiedAt
                LaundryDiagnostics.ujing(state.credential == nil ? "restore signedOut" : "restore signedIn")
            }
        } catch {
            LaundryDiagnostics.ujingFailure("restore", error)
        }
        do {
            if let state = try pangguaiStore.read() {
                credential = state.credential
                credentialModifiedAt = state.modifiedAt
            } else if let encrypted = pangguaiStore.defaults.data(forKey: legacyCacheKey) {
                let account = try pangguaiStore.open(encrypted)
                credential = account
                credentialModifiedAt = account.lastVerifiedAt
            }
        } catch { return }
        #if os(iOS)
        trackedOrderIDs = LaundryLiveActivities.trackedOrderIDs.filter {
            UJingOrder.isActivity($0) ? ujingCredential != nil : credential != nil
        }
        #endif
    }

    private func storeUJing(_ value: UJingCredential?, modifiedAt: Date) throws {
        do {
            try ujingStore.write(value, modifiedAt: modifiedAt)
        } catch {
            LaundryDiagnostics.ujingFailure("credentialWrite", error)
            throw error
        }
        ujingCredential = value
        ujingModifiedAt = modifiedAt
    }

    func setUJingCredential(_ value: UJingCredential?) throws {
        try storeUJing(value, modifiedAt: max(.now, ujingModifiedAt.addingTimeInterval(0.001)))
        LaundryDiagnostics.ujing(value == nil ? "signOut" : "credentialSaved")
        onCredentialChange()
    }

    func applyCloudUJing(_ value: UJingCredential?, modifiedAt: Date) throws {
        guard modifiedAt > ujingModifiedAt ||
                (modifiedAt == ujingModifiedAt && value == nil && ujingCredential != nil) else { return }
        try storeUJing(value, modifiedAt: modifiedAt)
        LaundryDiagnostics.ujing(value == nil ? "cloud signedOut" : "cloud restored")
    }

    func authorizedUJing<T>(_ step: StaticString, _ operation: (UJingCredential) async throws -> T) async throws -> T {
        guard let ujingCredential else {
            LaundryDiagnostics.ujingFailure(step, UJingError.loginRequired)
            throw UJingError.loginRequired
        }
        let version = ujingModifiedAt
        do {
            return try await LaundryDiagnostics.ujingRequest(step) { try await operation(ujingCredential) }
        } catch UJingError.loginRequired {
            // An expired session must not revoke a newer login on another device.
            if !Task.isCancelled, version == ujingModifiedAt, self.ujingCredential != nil {
                try storeUJing(nil, modifiedAt: version)
                LaundryDiagnostics.ujing("credentialExpired")
                onCredentialChange()
            }
            throw UJingError.loginRequired
        }
    }

    private func storeCredential(_ credential: LaundryCredential?, modifiedAt: Date) throws {
        try pangguaiStore.write(credential, modifiedAt: modifiedAt)
        pangguaiStore.defaults.removeObject(forKey: legacyCacheKey)
        monitors.removeAll()
        running = nil
        orderError = false
        self.credential = credential
        credentialModifiedAt = modifiedAt
    }

    func signIn(_ credential: LaundryCredential) throws {
        AppDebug.log("laundry.signIn")
        let date = max(.now, credential.lastVerifiedAt, credentialModifiedAt.addingTimeInterval(0.001))
        try storeCredential(credential, modifiedAt: date)
        onCredentialChange()
    }

    func signOut(expired: Bool = false) async throws {
        AppDebug.log("laundry.signOut expired=\(expired)")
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
        await LaundryLiveActivities.stopPangguai()
        trackedOrderIDs = LaundryLiveActivities.trackedOrderIDs
        #endif
    }

    func refreshUJingRunning(startActivities: Bool = true) async {
        guard ujingCredential != nil, ujingRequest == nil else { return }
        let request = UUID()
        ujingRequest = request
        defer { if ujingRequest == request { ujingRequest = nil } }
        do {
            let orders = try await authorizedUJing("runningOrders") { try await ujingOrders.fetchRunningOrders(credential: $0) }
            guard !Task.isCancelled, ujingRequest == request else { return }
            ujingRunning = orders
            ujingOrderError = false
            #if os(iOS)
            let version = ujingModifiedAt
            let active = orders.filter { ($0.estimatedEndTime ?? .distantPast) > .now }
            let ids = Set(active.map { $0.activityID(version: version) })
            for id in trackedOrderIDs where UJingOrder.isActivity(id) && !ids.contains(id) {
                await LaundryLiveActivities.stop(id)
            }
            for order in active {
                guard !Task.isCancelled, ujingRequest == request else { return }
                let tracked = LaundryLiveActivities.trackedOrderIDs.contains(order.activityID(version: version))
                if tracked || (startActivities && LaundryLiveActivities.autoStart) {
                    try? await LaundryLiveActivities.start(order, version: version)
                }
            }
            trackedOrderIDs = LaundryLiveActivities.trackedOrderIDs
            #endif
        } catch {
            if !Task.isCancelled, ujingRequest == request { ujingOrderError = true }
        }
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

    func startActivity(_ order: UJingOrder) async throws {
        guard ujingCredential != nil, ujingRunning.contains(order) else { return }
        try await LaundryLiveActivities.start(order, version: ujingModifiedAt)
        trackedOrderIDs = LaundryLiveActivities.trackedOrderIDs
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
        while !Task.isCancelled, credential != nil || ujingCredential != nil, !trackedOrderIDs.isEmpty {
            await refreshTrackedOrders()
            let delay = LaundryLiveActivities.nextForegroundCheck(for: trackedOrderIDs)
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
        }
    }

    func refreshTrackedOrders() async {
        if trackedOrderIDs.contains(where: { UJingOrder.isActivity($0) }) {
            await refreshUJingRunning(startActivities: false)
        }
        guard let credential, !checkingOrders else { return }
        checkingOrders = true
        defer { checkingOrders = false }
        for id in trackedOrderIDs where !UJingOrder.isActivity(id) {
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
        do {
            return try await AppDebug.measure("laundry.request \(T.self)") { try await operation(credential) }
        } catch LaundryAuthError.loginRequired {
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
