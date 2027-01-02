import Foundation
import Observation
import OSLog
import WUSTFoundation

extension LaundryOrderSnapshot {
    var estimatedEnd: Date? {
        remainingSeconds.map { observedAt.addingTimeInterval(Double($0)) }
    }
}

extension SmartLaundryOrder {
    var machineTitle: String {
        [deviceTypeName ?? String(localized: "洗衣机"), deviceNo].compactMap { $0 }.joined(separator: " ")
    }

    static func isActivity(_ id: String) -> Bool { id.hasPrefix("ujing:") }

    func activityID(version: Date) -> String {
        "ujing:\(version.timeIntervalSinceReferenceDate.bitPattern):\(id)"
    }
}

/// The same account key is used for the local namespace and its private cloud records.
/// Older installations had one unlabelled set of device credentials and preferences.
struct LaundryAccountStorage {
    private static let legacyOwnerKey = "laundry.legacyOwner.v1"
    let defaults: UserDefaults
    let recordName: String
    #if os(iOS)
    let activityOwnerID: UUID
    func ownsActivity(_ owner: UUID?) -> Bool {
        if let owner { return activityOwnerID == owner }
        return ownsLegacy
    }
    #endif
    var ownsLegacy: Bool { defaults.string(forKey: Self.legacyOwnerKey) == recordName }

    init(studentID: String?, defaults: UserDefaults) {
        self.defaults = defaults
        if let studentID, !studentID.isEmpty {
            recordName = CloudPayloadCrypto.recordName(studentID: studentID)
        } else {
            recordName = "preview"
        }
        #if os(iOS)
        let activityKey = "laundry.activityOwner." + recordName
        if let saved = defaults.string(forKey: activityKey), let existing = UUID(uuidString: saved) {
            activityOwnerID = existing
        } else {
            activityOwnerID = UUID()
            if recordName != "preview" { defaults.set(activityOwnerID.uuidString, forKey: activityKey) }
        }
        #endif
    }

    func key(_ name: String) -> String { name + "." + recordName }

    static func needsLegacyOwner(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: legacyOwnerKey) == nil
    }

    /// Run before the first new login. A later account must never claim a previous
    /// installation's data. Leave ambiguous legacy records untouched and inaccessible.
    static func reserveLegacyOwner(_ accounts: [WUSTAccount], in defaults: UserDefaults) {
        guard needsLegacyOwner(in: defaults) else { return }
        let owner: String
        if accounts.count == 1, let account = accounts.first,
           account.lastLoginAt != nil, !account.studentID.isEmpty {
            owner = CloudPayloadCrypto.recordName(studentID: account.studentID)
        } else {
            owner = "unassigned"
        }
        defaults.set(owner, forKey: legacyOwnerKey)
    }

    func migratePreference(_ name: String) {
        guard ownsLegacy, let original = defaults.object(forKey: name) else { return }
        if defaults.object(forKey: key(name)) == nil { defaults.set(original, forKey: key(name)) }
        defaults.removeObject(forKey: name)
    }
}

private struct LaundryCredentialStore<Credential: Codable> {
    let storage: LaundryAccountStorage
    let name: String
    let identity: String
    var legacy: (key: String, verifiedAt: KeyPath<Credential, Date>)? = nil
    private var defaults: UserDefaults { storage.defaults }
    private var stateKey: String { storage.key(name) }
    private var binding: Data { Data(storage.key(identity).utf8) }

    private struct StoredCredential: Codable {
        let ciphertext: Data?
        let modifiedAt: Date
    }

    func read() throws -> (credential: Credential?, modifiedAt: Date)? {
        if let data = defaults.data(forKey: stateKey) {
            return try decode(data, binding: binding)
        }
        guard storage.ownsLegacy else { return nil }
        let legacyBinding = Data(identity.utf8)
        let previous: (credential: Credential?, modifiedAt: Date)
        if let data = defaults.data(forKey: name) {
            previous = try decode(data, binding: legacyBinding)
        } else if let legacy, let encrypted = defaults.data(forKey: legacy.key) {
            let credential = try open(encrypted, binding: legacyBinding)
            previous = (credential, credential[keyPath: legacy.verifiedAt])
        } else {
            return nil
        }
        // Re-seal with the student namespace before dropping the old copy. A locked
        // Keychain or a failed decode leaves the legacy item available for retry.
        try write(previous.credential, modifiedAt: previous.modifiedAt)
        return previous
    }

    private func decode(_ data: Data, binding: Data) throws -> (credential: Credential?, modifiedAt: Date) {
        let stored = try JSONDecoder().decode(StoredCredential.self, from: data)
        return (try stored.ciphertext.map { try open($0, binding: binding) }, stored.modifiedAt)
    }

    private func open(_ data: Data, binding: Data) throws -> Credential {
        let bytes = try AccountDataVault.open(data, authenticating: binding)
        return try JSONDecoder().decode(Credential.self, from: bytes)
    }

    func write(_ credential: Credential?, modifiedAt: Date) throws {
        let ciphertext = try credential.map {
            try AccountDataVault.seal(JSONEncoder().encode($0), authenticating: binding)
        }
        let stored = StoredCredential(ciphertext: ciphertext, modifiedAt: modifiedAt)
        defaults.set(try JSONEncoder().encode(stored), forKey: stateKey)
        if storage.ownsLegacy {
            defaults.removeObject(forKey: name)
            if let legacy { defaults.removeObject(forKey: legacy.key) }
        }
    }
}

@Observable
final class LaundrySession {
    private(set) var credential: LaundryCredential?
    private(set) var running: [LaundryOrderSnapshot]?
    private(set) var orderFailure: WUSTFailure?
    private(set) var trackedOrderIDs: Set<String> = []
    enum WasherCheckout {
        case awaitingOrder(DeviceAttempt.Record)
        case created(String, status: Int? = nil)
    }

    @ObservationIgnored private var activeCashiers: [String: UUID] = [:]

    func claimCashier(_ orderID: String) throws -> UUID {
        guard !closed, credential != nil, !orderID.isEmpty, activeCashiers[orderID] == nil else {
            throw DeviceAttempt.Failure.pending
        }
        let id = UUID()
        activeCashiers[orderID] = id
        return id
    }

    func endCashier(_ orderID: String, claim: UUID) {
        if activeCashiers[orderID] == claim { activeCashiers[orderID] = nil }
    }

    private var washerCheckouts: [String: [String: WasherCheckout]] = [:]
    private var checkingOrders = false
    private var monitors: [String: LaundryOrderMonitor] = [:]
    let storage: LaundryAccountStorage
    let preferences: LaundryPreferences
    let ujingPreferences: LaundryPreferences
    private(set) var lastProvider: LaundryPreferences.Provider

    func rememberProvider(_ provider: LaundryPreferences.Provider) {
        guard !closed, provider != lastProvider else { return }
        lastProvider = provider
        storage.defaults.set(provider.rawValue, forKey: storage.key("laundry.lastProvider"))
    }

    private(set) var closed = false
    private let pangguaiStore: LaundryCredentialStore<LaundryCredential>
    #if os(iOS)
    private let life798Store: LaundryCredentialStore<UtilityCredential>
    private(set) var life798Credential: UtilityCredential?
    let life798 = UtilityClient()
    private(set) var life798Pending: UtilityDevice?
    private(set) var dispenserRecord: DeviceAttempt.Record?

    func dispenserSlot(_ token: UtilityCredential) throws -> DeviceAttempt {
        guard !closed, token == life798Credential else { throw CancellationError() }
        return try DeviceAttempt(storage: storage, owner: DeviceAttempt.scope(token), kind: .dispenser, resource: "active")
    }

    func restoreDispenser() {
        dispenserRecord = nil
        life798Pending = nil
        guard let token = life798Credential, let saved = try? dispenserSlot(token).read(),
              let id = saved.mode, let device = UtilityDevice("https://i.ilife798.com/q/1/" + id) else { return }
        dispenserRecord = saved
        life798Pending = device
    }

    var life798Busy = false

    func setLife798Credential(_ token: UtilityCredential?) throws {
        guard !closed else { throw CancellationError() }
        try life798Store.write(token, modifiedAt: .now)
        life798Credential = token
        restoreDispenser()
    }
    #endif
    private let ujingStore: LaundryCredentialStore<SmartLaundryCredential>
    private(set) var ujingCredential: SmartLaundryCredential? {
        didSet {
            lastUJingRooms = nil
            ujingRunning = []
            ujingOrderFailure = nil
            ujingRequest = nil
            #if os(iOS)
            let expired = trackedOrderIDs.filter { SmartLaundryOrder.isActivity($0) }
            trackedOrderIDs.subtract(expired)
            if !closed, !expired.isEmpty {
                Task { [storage] in for id in expired { await LaundryLiveActivities.stop(id, owner: storage) } }
            }
            #endif
        }
    }

    // 只在当前登录会话内复用上次成功结果，不保存定位坐标。
    private(set) var lastUJingRooms: (stores: [SmartLaundryStore], isNearby: Bool)?

    func rememberUJingRooms(_ stores: [SmartLaundryStore], isNearby: Bool, version: Date) {
        guard ujingCredential != nil, version == ujingModifiedAt else { return }
        lastUJingRooms = (stores, isNearby)
    }

    private(set) var ujingRunning: [SmartLaundryOrder] = []
    private(set) var ujingOrderFailure: WUSTFailure?
    private var ujingRequest: UUID?
    private let ujingOrders = SmartLaundryDiscovery()
    private(set) var ujingModifiedAt = Date.distantPast
    private let logger = Logger(subsystem: "top.listfx.FiveEggs", category: "Laundry")
    private let onCredentialChange: () -> Void
    private(set) var credentialModifiedAt = Date.distantPast

    init(studentID: String? = nil, defaults: UserDefaults = .standard, onCredentialChange: @escaping () -> Void = {}) {
        let storage = LaundryAccountStorage(studentID: studentID, defaults: defaults)
        self.storage = storage
        storage.migratePreference("laundry.lastProvider")
        let savedProvider = defaults.string(forKey: storage.key("laundry.lastProvider"))
        lastProvider = savedProvider.flatMap(LaundryPreferences.Provider.init(rawValue:)) ?? .pangguai
        preferences = LaundryPreferences(storage: storage)
        ujingPreferences = LaundryPreferences(storage: storage, provider: .ujing)
        self.onCredentialChange = onCredentialChange
        pangguaiStore = .init(storage: storage, name: "laundryCredentialState.v1",
                              identity: "fiveeggs.laundry.credential", legacy: ("encryptedLaundryCredential", \.lastVerifiedAt))
        #if os(iOS)
        life798Store = .init(storage: storage, name: "life798CredentialState.v1", identity: "fiveeggs.life798.credential")
        #endif
        ujingStore = .init(storage: storage, name: "ujingCredentialState.v1", identity: "fiveeggs.ujing.credential")
    }

    /// Detach outstanding reads and invalidate callbacks without signing out this
    /// student's independent service accounts on other devices.
    func close(preservingActivities: Bool = false) {
        guard !closed else { return }
        closed = true
        preferences.close()
        ujingPreferences.close()
        credential = nil
        ujingCredential = nil
        #if os(iOS)
        life798Credential = nil
        life798Pending = nil
        dispenserRecord = nil
        if !preservingActivities { LaundryLiveActivities.dismissOwned(by: storage) }
        #endif
        trackedOrderIDs = []
        monitors.removeAll()
        activeCashiers.removeAll()
        washerCheckouts.removeAll()
        running = nil
    }

    func restore() {
        guard !closed else { return }
        #if os(iOS)
        do { life798Credential = try life798Store.read()?.credential; restoreDispenser() }
        catch { logger.error("Could not restore Life798 credential") }
        #endif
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
            }
        } catch { return }
        #if os(iOS)
        reloadTrackedIDs()
        #endif
    }

    private func storeUJing(_ value: SmartLaundryCredential?, modifiedAt: Date) throws {
        guard !closed else { throw CancellationError() }
        do {
            try ujingStore.write(value, modifiedAt: modifiedAt)
        } catch {
            LaundryDiagnostics.ujingFailure("credentialWrite", error)
            throw error
        }
        ujingCredential = value
        ujingModifiedAt = modifiedAt
    }

    func setUJingCredential(_ value: SmartLaundryCredential?) throws {
        try storeUJing(value, modifiedAt: max(.now, ujingModifiedAt.addingTimeInterval(0.001)))
        LaundryDiagnostics.ujing(value == nil ? "signOut" : "credentialSaved")
        onCredentialChange()
    }

    func applyCloudUJing(_ value: SmartLaundryCredential?, modifiedAt: Date) throws {
        guard modifiedAt > ujingModifiedAt ||
                (modifiedAt == ujingModifiedAt && value == nil && ujingCredential != nil) else { return }
        try storeUJing(value, modifiedAt: modifiedAt)
        LaundryDiagnostics.ujing(value == nil ? "cloud signedOut" : "cloud restored")
    }

    func authorizedUJing<T>(_ step: StaticString, _ operation: (SmartLaundryCredential) async throws -> T) async throws -> T {
        guard let ujingCredential else {
            LaundryDiagnostics.ujingFailure(step, SmartLaundryError.loginRequired)
            throw SmartLaundryError.loginRequired
        }
        let version = ujingModifiedAt
        do {
            let result = try await LaundryDiagnostics.ujingRequest(step) { try await operation(ujingCredential) }
            guard !closed, self.ujingCredential != nil, version == ujingModifiedAt else { throw CancellationError() }
            return result
        } catch where WUSTOperation.laundryOrder.failure(for: error).code == .expired {
            // An expired session must not revoke a newer login on another device.
            if !Task.isCancelled, version == ujingModifiedAt, self.ujingCredential != nil {
                try storeUJing(nil, modifiedAt: version)
                LaundryDiagnostics.ujing("credentialExpired")
                onCredentialChange()
            }
            throw SmartLaundryError.loginRequired
        }
    }

    private func storeCredential(_ credential: LaundryCredential?, modifiedAt: Date) throws {
        guard !closed else { throw CancellationError() }
        try pangguaiStore.write(credential, modifiedAt: modifiedAt)
        monitors.removeAll()
        running = nil
        orderFailure = nil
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
            orderFailure = WUSTOperation.deviceLogin.failure(for: error)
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
        await LaundryLiveActivities.stopPangguai(owner: storage)
        reloadTrackedIDs()
        #endif
    }

    func refreshUJingRunning(startActivities: Bool = true) async {
        guard ujingCredential != nil, ujingRequest == nil else { return }
        let request = UUID()
        ujingRequest = request
        defer { if ujingRequest == request { ujingRequest = nil } }
        do {
            let orders = try await WUSTOperation.laundryOrder.perform {
                try await authorizedUJing("runningOrders") { try await ujingOrders.fetchRunningOrders(credential: $0) }
            }
            guard !Task.isCancelled, ujingRequest == request else { return }
            ujingRunning = orders
            ujingOrderFailure = nil
            #if os(iOS)
            let version = ujingModifiedAt
            let active = orders.filter { ($0.estimatedEndTime ?? .distantPast) > .now }
            let ids = Set(active.map { $0.activityID(version: version) })
            for id in trackedOrderIDs where SmartLaundryOrder.isActivity(id) && !ids.contains(id) {
                await LaundryLiveActivities.stop(id, owner: storage)
            }
            for order in active {
                guard !Task.isCancelled, ujingRequest == request else { return }
                let tracked = LaundryLiveActivities.trackedOrderIDs(for: storage).contains(order.activityID(version: version))
                if tracked || (startActivities && LaundryLiveActivities.autoStart) {
                    try? await LaundryLiveActivities.start(order, version: version, owner: storage)
                }
            }
            reloadTrackedIDs()
            #endif
        } catch {
            guard !Task.isCancelled, !(error is CancellationError), !closed, ujingRequest == request else { return }
            ujingOrderFailure = WUSTOperation.laundryOrder.failure(for: error)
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
            orderFailure = nil
            #if os(iOS)
            await LaundryLiveActivities.reconcile(snapshots, owner: storage)
            guard !closed, self.credential != nil, credentialModifiedAt == credentialVersion else { return }
            if LaundryLiveActivities.autoStart {
                for snapshot in snapshots where snapshot.order.isRunningWasher {
                    guard !Task.isCancelled, !closed, credentialModifiedAt == credentialVersion else { return }
                    try? await LaundryLiveActivities.start(snapshot, owner: storage)
                }
                await LaundryLiveActivities.reconcile(snapshots, owner: storage)
            }
            reloadTrackedIDs()
            #endif
        } catch where WUSTOperation.deviceLogin.failure(for: error).code == .expired {
            guard !Task.isCancelled, credentialModifiedAt == credentialVersion,
                  self.credential?.userID == credential.userID else { return }
            await expireCredential()
        } catch {
            guard !Task.isCancelled, !(error is CancellationError), !closed,
                  credentialModifiedAt == credentialVersion, self.credential?.userID == credential.userID else { return }
            let failure = WUSTOperation.deviceRead.failure(for: error)
            orderFailure = failure
            LaundryDiagnostics.record("runningOrders failed code=\(failure.code.rawValue) diagnostic=\(failure.diagnosticID)")
        }
    }

    #if os(iOS)
    private func reloadTrackedIDs() {
        guard !closed else { return }
        trackedOrderIDs = LaundryLiveActivities.trackedOrderIDs(for: storage).filter {
            SmartLaundryOrder.isActivity($0) ? ujingCredential != nil : credential != nil
        }
    }

    var watchActivities: [WatchSnapshot.Washer]? {
        LaundryLiveActivities.watchTimers(for: trackedOrderIDs, owner: storage)
    }

    func startActivity(_ order: SmartLaundryOrder) async throws {
        guard ujingCredential != nil, ujingRunning.contains(order) else { return }
        try await LaundryLiveActivities.start(order, version: ujingModifiedAt, owner: storage)
        reloadTrackedIDs()
    }

    func startActivity(_ snapshot: LaundryOrderSnapshot) async throws {
        guard let credential else { return }
        do {
            try await LaundryLiveActivities.start(snapshot, owner: storage)
        } catch {
            LaundryDiagnostics.failure("washer timer start", error)
            throw error
        }
        guard !closed, self.credential?.userID == credential.userID else { return }
        monitors[snapshot.order.id] = LaundryOrderMonitor(orderID: snapshot.order.id, credential: credential, initialSnapshot: snapshot)
        reloadTrackedIDs()
    }

    func stopActivity(_ id: String) async {
        await LaundryLiveActivities.stop(id, owner: storage)
        monitors.removeValue(forKey: id)
        reloadTrackedIDs()
    }

    func maintainActivities() async {
        while !Task.isCancelled, credential != nil || ujingCredential != nil, !trackedOrderIDs.isEmpty {
            await refreshTrackedOrders()
            guard !closed, !trackedOrderIDs.isEmpty else { return }
            let delay = LaundryLiveActivities.nextForegroundCheck(for: trackedOrderIDs, owner: storage)
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
        }
    }

    func refreshTrackedOrders() async {
        if trackedOrderIDs.contains(where: { SmartLaundryOrder.isActivity($0) }) {
            await refreshUJingRunning(startActivities: false)
        }
        guard let credential, !checkingOrders else { return }
        checkingOrders = true
        defer { checkingOrders = false }
        for id in trackedOrderIDs where !SmartLaundryOrder.isActivity(id) {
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
                    await LaundryLiveActivities.reconcile([snapshot], owner: storage, only: id)
                } else if snapshot.order.orderStatus == 3 {
                    await LaundryLiveActivities.reconcile([], owner: storage, only: id)
                }
            } catch {
                if !Task.isCancelled { LaundryDiagnostics.failure("washer timer refresh", error) }
                continue
            }
        }
        reloadTrackedIDs()
    }
    #endif
}

extension LaundrySession {
    func authorized<T>(_ operation: (LaundryCredential) async throws -> T) async throws -> T {
        try Task.checkCancellation()
        guard !closed, let credential else { throw LaundryAuthError.loginRequired }
        let credentialVersion = credentialModifiedAt
        do {
            let result = try await AppDebug.measure("laundry.request \(T.self)") { try await operation(credential) }
            guard !closed, self.credential?.userID == credential.userID,
                  credentialVersion == credentialModifiedAt else { throw CancellationError() }
            return result
        } catch where WUSTOperation.deviceLogin.failure(for: error).code == .expired {
            if !Task.isCancelled, credentialModifiedAt == credentialVersion,
               self.credential?.userID == credential.userID {
                await expireCredential()
            }
            throw LaundryAuthError.loginRequired
        }
    }
}

extension LaundrySession {
    func smartAttempt(_ kind: DeviceAttempt.Kind, resource: String, version: Date) throws -> DeviceAttempt {
        guard !closed, version == ujingModifiedAt, let credential = ujingCredential else { throw CancellationError() }
        return try DeviceAttempt(storage: storage, owner: DeviceAttempt.scope(credential), kind: kind, resource: resource)
    }

    func attempt(_ kind: DeviceAttempt.Kind, resource: String) throws -> DeviceAttempt {
        guard !closed, let owner = credential?.userID else { throw LaundryAuthError.loginRequired }
        return try DeviceAttempt(storage: storage, owner: owner, kind: kind, resource: resource)
    }

    func reviewWasher(_ record: DeviceAttempt.Record, goodsID: String) throws {
        guard let user = credential?.userID else { throw LaundryAuthError.loginRequired }
        let slot = try attempt(.washer, resource: goodsID)
        try slot.releaseAfterReview(record)
        washerCheckouts[user]?[goodsID] = nil
    }

    func washerCheckout(for goodsID: String) -> WasherCheckout? {
        guard let userID = credential?.userID else { return nil }
        return washerCheckouts[userID]?[goodsID]
    }

    func createWasherCheckout(goodsID: String, skuID: String) async throws {
        try await createWasherCheckout(goodsID: goodsID, skuID: skuID) { account in
            try await LaundryDeviceStartService().createTrade(goodsID: goodsID, modeID: skuID, credential: account).orderID
        }
    }

    func createWasherCheckout(goodsID: String, skuID: String,
                              submit: (LaundryCredential) async throws -> String) async throws {
        try Task.checkCancellation()
        guard let userID = credential?.userID else { throw LaundryAuthError.loginRequired }
        guard washerCheckout(for: goodsID) == nil else { return }
        let slot = try attempt(.washer, resource: goodsID)
        if let saved = try slot.read() {
            washerCheckouts[userID, default: [:]][goodsID] = saved.order.map {
                .created($0, status: saved.status)
            } ?? .awaitingOrder(saved)
            return
        }
        let record = try slot.begin(mode: skuID)
        defer { slot.finishRequest(record) }
        washerCheckouts[userID, default: [:]][goodsID] = .awaitingOrder(record)
        do {
            let orderID = try await authorized(submit)
            washerCheckouts[userID, default: [:]][goodsID] = .created(orderID)
            try slot.attach(orderID, to: record)
        } catch {
            if let failure = error as? WUSTFailure, failure.recovery != .checkResult,
               [.busy, .denied, .input].contains(failure.code) {
                try slot.resolve(record)
                washerCheckouts[userID]?[goodsID] = nil
            }
            throw error
        }
    }

    func recordWasherPayment(orderID: String, status: Int) {
        guard [2, 3].contains(status), let userID = credential?.userID,
              let entry = washerCheckouts[userID]?.first(where: {
                  if case .created(let id, let previous) = $0.value { return id == orderID && previous != 3 }
                  return false
              }) else { return }
        if let slot = try? attempt(.washer, resource: entry.key), let pending = try? slot.read(), pending.order == orderID {
            try? slot.attach(orderID, to: pending, status: status)
        }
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
        if device.isWasher, let goodsID = device.goodsID, let userID = credential?.userID {
            let slot = try attempt(.washer, resource: goodsID)
            if let record = try slot.read(), record.status != 3 {
                washerCheckouts[userID, default: [:]][goodsID] = record.order.map {
                    .created($0, status: record.status)
                } ?? .awaitingOrder(record)
            } else {
                if let record = try slot.read() { try slot.resolve(record) }
                washerCheckouts[userID]?[goodsID] = nil
            }
        }
        return device
    }
}
