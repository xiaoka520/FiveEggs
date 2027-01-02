import Foundation
import Observation
import WUSTFoundation

/// Presentation and lookup data only. Readings and session credentials are not part of this record.
struct CampusMeterPreferences: Codable, Equatable {
    let account: String
    let primary: CampusElectricityLocation.Bookmark
    var additional: CampusElectricityLocation.Bookmark?
    var additionalModifiedAt: Date?

    typealias ManualMeter = CloudTimetable.Version<CampusElectricityLocation.Bookmark?>

    var manualMeter: ManualMeter? {
        guard additional != nil || additionalModifiedAt != nil else { return nil }
        return ManualMeter(value: additional, modifiedAt: additionalModifiedAt ?? .distantPast)
    }

    static func item(for studentID: String) -> LearningItem {
        LearningItem(service: "campusCard.meters", studentID: studentID, cloud: false)
    }
}

@MainActor @Observable
final class CampusCardSession {
    typealias Login = (String, String) async throws -> CampusCardClient
    private let sync: CampusCardSync
    var studentID: String { sync.studentID }
    var syncEnabled: Bool { sync.enabled }
    private var item: LearningItem { sync.active }
    private var activeRevision: UUID?
    private let login: Login
    private let resume: (CampusCardSessionSnapshot) -> CampusCardClient
    @ObservationIgnored private var reads: CampusCardReadSession?
    private var client: CampusCardClient? {
        didSet {
            if let previous = reads { Task { await previous.close() } }
            // This model owns the account-bound Keychain transaction in remember(_:using:).
            reads = client.map { CampusCardReadSession(client: $0, onPersistenceFailure: { _ in }) }
        }
    }
    private var renewalDeferred = false
    private(set) var generation = UUID()
    private(set) var submittingCardChange = false
    private var recovery: Task<Void, Never>?
    private var cardRequest: Task<Void, Never>?
    private var meterRequest: Task<Void, Never>?
    @ObservationIgnored var onHistoryChange: (() -> Void)?
    private(set) var historyRevision = 0
    @ObservationIgnored var onMeterChange: (() -> Void)?
    private var visible = false
    private var balanceOnly = false
    private var preferences: CampusMeterPreferences?
    private var needsNewLocations = false
    private var defaultKnown = false
    private(set) var savingDefault = false
    private(set) var meterNotice: String?
    var canEditMeters: Bool { defaultKnown && !loading && !expired && !restoring && !closed }
    private(set) var closed = false
    private(set) var expired = false
    private(set) var checked = false
    private(set) var hasSavedLogin = false
    private(set) var account: String
    private(set) var notice: String?
    private(set) var summary = CampusCardResult()
    private(set) var selection = MeterSelection<CampusElectricityLocation>()

    init(studentID: String,
         resume: @escaping (CampusCardSessionSnapshot) -> CampusCardClient = CampusCardClient.init(snapshot:),
         login: @escaping Login = { account, password in
        let challenge = try await CampusCardLogin.challenge()
        try Task.checkCancellation()
        guard CampusCardLogin.isValidPassword(password) else { throw CampusCardError.invalidCardPassword }
        let code = try await CaptchaModelQueue.shared.recognize { try await challenge.recognizedCaptcha() }
        try Task.checkCancellation()
        return try await challenge.login(account: account, password: password, captcha: code)
    }) {
        account = studentID
        sync = CampusCardSync(studentID: studentID)
        self.login = login
        self.resume = resume
    }

    var signedIn: Bool { client != nil }
    var restoring: Bool { recovery != nil }
    var loading: Bool { cardRequest != nil || meterRequest != nil }

    func leave() { visible = false }

    var paymentBalance: Decimal? {
        guard signedIn, !expired, !closed, !renewalDeferred else { return nil }
        return summary.card
    }

    // Payment views reuse the card session without opening the meter dashboard.
    func refreshPaymentBalance(afterPayment: Bool = false) async {
        if afterPayment {
            await recovery?.value
            await cardRequest?.value
            await meterRequest?.value
        }
        guard !Task.isCancelled, !closed, !restoring, !loading else { return }
        balanceOnly = !visible
        if signedIn && !expired { refresh() }
        else { restore() }
    }

    func collectDailyReadings() async {
        guard !closed, !Task.isCancelled, !item.studentID.isEmpty,
              let data = try? CampusMeterPreferences.item(for: item.studentID).read(),
              let saved = try? JSONDecoder().decode(CampusMeterPreferences.self, from: data) else { return }
        MeterHistory.schedule()
        guard !sync.explicitlySignedOut, !loading, !restoring, !savingDefault,
              let histories = try? MeterHistory.read(item.studentID) else { return }
        let meters = [saved.primary, saved.additional].compactMap { $0 }
        // Replace legacy 08:00 requests even if today's readings are already cached.
        for history in histories where history.account == saved.account && meters.contains(history.meter) {
            if let reminder = history.reminder, reminder.enabled,
               history.samples.last?.date ?? .distantPast >= MeterSample.start(daysAgo: 0) {
                reminder.update(history.samples)
            }
        }
        guard meters.contains(where: { meter in
                  !histories.contains { $0.account == saved.account && $0.meter == meter &&
                      ($0.samples.last?.date ?? .distantPast) >= MeterSample.start(daysAgo: 0) }
              }) else { return }
        balanceOnly = false
        if signedIn && !expired {
            guard account == saved.account else { return }
            refresh()
        } else {
            guard let data = try? item.read(),
                  let credential = try? JSONDecoder().decode(CampusCardCredential.self, from: data),
                  credential.account == saved.account else { return }
            restore()
        }
        await cardRequest?.value
        await meterRequest?.value
        await recovery?.value
    }

    func open() {
        balanceOnly = false
        visible = true
        guard !closed, !restoring else { return }
        checked = true
        if signedIn && !expired { refresh() }
        else { restore() }
    }

    func signIn(_ client: CampusCardClient, account: String, password: String, save: Bool) {
        guard !closed, !restoring, !signedIn || expired else { return }
        balanceOnly = false
        notice = nil
        if account != self.account {
            MeterHistory.reconcile(item.studentID)
            preferences = nil
            selection = .init()
            summary = .init()
        }
        self.account = account
        sync.explicitlySignedOut = false
        renewalDeferred = false
        do {
            if save {
                var credential = CampusCardCredential(account: account, password: password, snapshot: client.snapshot)
                try store(&credential, replacing: true)
            } else {
                try item.remove()
            }
            hasSavedLogin = save
        } catch {
            notice = String(localized: "无法更新本机钥匙串，请重新登录一卡通。")
        }
        cancelQueries()
        if selection.paths.isEmpty { restoreMeterCards() }
        recovery = Task {
            defer { if !Task.isCancelled { recovery = nil } }
            await activateOrReport(client)
        }
    }

    func close() {
        closed = true
        clearSession()
    }

    func signOut() {
        guard !closed else { return }
        do {
            try? CardMonthCache.item(for: item.studentID).remove()
            try item.remove()
            sync.explicitlySignedOut = true
            for history in (try? MeterHistory.read(item.studentID)) ?? [] {
                history.reminder?.cancel()
            }
            hasSavedLogin = false
            notice = nil
            clearSession()
            account = item.studentID
        } catch {
            notice = String(localized: "未能清除校园卡密码，请重试退出。")
        }
    }

    private func cancelQueries() {
        generation = UUID()
        defaultKnown = false
        savingDefault = false
        meterNotice = nil
        cardRequest?.cancel()
        meterRequest?.cancel()
        cardRequest = nil
        meterRequest = nil
    }

    private func clearSession() {
        recovery?.cancel()
        recovery = nil
        cancelQueries()
        client = nil
        activeRevision = nil
        preferences = nil
        needsNewLocations = false
        renewalDeferred = false
        selection = .init()
        summary = CampusCardResult()
        expired = false
    }

    func syncSettingChanged() {
        guard !closed else { return }
        if signedIn && !hasSavedLogin && (try? item.read()) == nil { return }
        let wasChecked = checked
        clearSession()
        hasSavedLogin = false
        account = sync.studentID
        notice = nil
        if wasChecked && visible { restore() }
    }

    private func store(_ credential: inout CampusCardCredential, replacing: Bool = false) throws {
        if !replacing && sync.enabled {
            guard let data = try item.read() else { throw CancellationError() }
            let current = try JSONDecoder().decode(CampusCardCredential.self, from: data)
            guard current.account == credential.account, current.revision == activeRevision else {
                throw CancellationError()
            }
        }
        credential.revision = UUID()
        credential.modifiedAt = .now
        try item.write(JSONEncoder().encode(credential))
        activeRevision = credential.revision
    }

    private func restore() {
        guard !closed, !restoring, !item.studentID.isEmpty else { return }
        do {
            guard let data = try item.read() else {
                if sync.enabled && hasSavedLogin {
                    clearSession()
                    hasSavedLogin = false
                    account = sync.studentID
                }
                return
            }
            let saved = try JSONDecoder().decode(CampusCardCredential.self, from: data)
            sync.explicitlySignedOut = false
            let changed = activeRevision != saved.revision
            activeRevision = saved.revision
            hasSavedLogin = true
            cancelQueries()
            notice = nil
            if account != saved.account {
                preferences = nil
                client = nil
                summary = .init()
                selection = .init()
            }
            account = saved.account
            if client == nil { restoreMeterCards() }
            if client == nil || changed, let snapshot = saved.snapshot {
                // On relaunch the normal reads validate the token, without a separate probe.
                client = resume(snapshot)
                needsNewLocations = true
                expired = false
                refresh()
                return
            }
            expired = true
            recovery = Task {
                defer { if !Task.isCancelled { recovery = nil } }
                await recover(saved)
            }
        } catch {
            notice = String(localized: "无法更新本机钥匙串，请重新登录一卡通。")
        }
    }

    private func recover(_ credential: CampusCardCredential) async {
        var saved = credential
        if saved.snapshot != nil, let client, let reads {
            let renewed: CampusCardClient
            let current = generation
            do {
                renewed = try await reads.replacement(for: client)
            } catch let failure as WUSTFailure where failure.code == .noRefresh || failure.code == .refreshRejected {
                // Only a missing or rejected refresh token permits a password submission.
                guard !Task.isCancelled, current == generation, self.reads === reads else { return }
                saved.snapshot = nil
                await recoverWithPassword(saved)
                return
            } catch {
                guard !Task.isCancelled, current == generation, self.reads === reads else { return }
                // Keep the refresh token on transport, server and decoding failures.
                expired = false
                renewalDeferred = true
                let issue = String(localized: "查询失败，请稍后重试")
                if summary.displayedCard == nil { summary.cardError = issue }
                for index in summary.meters.indices where summary.meters[index].loading {
                    summary.meters[index].error = issue
                    summary.meters[index].loading = false
                }
                restoreFailedMeterHistory()
                notice = summary.hasReadings ? String(localized: "下方为上次查询结果。") : nil
                return
            }
            guard !Task.isCancelled, current == generation, self.reads === reads else { return }
            remember(renewed, using: saved)
            await activateOrReport(renewed)
            return
        }
        await recoverWithPassword(saved)
    }

    private func remember(_ client: CampusCardClient, using credential: CampusCardCredential) {
        var saved = credential
        saved.snapshot = client.snapshot
        saved.succeeded()
        do { try store(&saved) }
        catch { notice = WUSTFailureReason.saveFailed.localizedDescription }
    }

    private func recoverWithPassword(_ credential: CampusCardCredential) async {
        guard CampusCardLogin.isValidPassword(credential.password) else {
            expired = true
            notice = String(localized: "请使用 6 位数字校园卡密码重新登录。")
            return
        }
        var saved = credential
        for _ in 0..<2 {
            guard !Task.isCancelled else { return }
            guard let attempt = saved.reserve(at: .now) else {
                notice = String(localized: "自动恢复已暂停，30 分钟内最多重试一次。可手动登录。")
                return
            }
            do {
                try store(&saved)
            } catch {
                notice = String(localized: "无法更新本机钥匙串，请重新登录一卡通。")
                return
            }
            do {
                let newClient = try await login(saved.account, saved.password)
                try Task.checkCancellation()
                try await activate(newClient)
                remember(newClient, using: saved)
                return
            } catch {
                guard !Task.isCancelled else { return }
                expired = true
                if attempt == .retry { break }
            }
        }
        notice = String(localized: "自动恢复失败，请手动登录一卡通。")
    }

    private func activateOrReport(_ client: CampusCardClient) async {
        do { try await activate(client) }
        catch is CancellationError { return }
        catch { notice = message(for: error) }
    }

    private func activate(_ newClient: CampusCardClient) async throws {
        try Task.checkCancellation()
        needsNewLocations = true
        client = newClient
        expired = false
        refresh()
        await cardRequest?.value
        await meterRequest?.value
        try Task.checkCancellation()
        if expired { throw CampusCardError.loginRequired }
    }

    private func handleExpiry() {
        guard !expired, !closed else { return }
        expired = true
        cancelQueries()
        if !restoring && hasSavedLogin { restore() }
    }

    func refresh() {
        guard let client, !loading, !expired else { return }
        if sync.enabled && hasSavedLogin && !restoring {
            do {
                let current = try item.read().map { try JSONDecoder().decode(CampusCardCredential.self, from: $0) }
                if current == nil || current?.revision != activeRevision || current?.account != account {
                    restore()
                    return
                }
            } catch {
                notice = String(localized: "无法读取一卡通钥匙串，请稍后重试。")
                return
            }
        }
        if renewalDeferred {
            renewalDeferred = false
            restore()
            return
        }
        let requestedBalanceOnly = balanceOnly
        cardRequest = Task {
            do {
                let value = try await WUSTOperation.balance.perform { try await client.fetchCardBalance().yuan }
                guard !Task.isCancelled else { return }
                summary.card = value
                summary.cardError = nil
            } catch {
                guard !Task.isCancelled else { return }
                if isAccessExpired(error) { handleExpiry(); return }
                summary.card = nil
                summary.cardError = message(for: error)
            }
            cardRequest = nil
            if requestedBalanceOnly && visible { refreshMeters(client) }
        }
        if !balanceOnly { refreshMeters(client) }
    }

    private func refreshMeters(_ client: CampusCardClient) {
        meterNotice = nil
        meterRequest = Task {
            await readDefault(client)
            if !Task.isCancelled {
                restoreFailedMeterHistory()
                meterRequest = nil
            }
        }
    }

    func locations(under parent: CampusElectricityLocation?) async throws -> [CampusElectricityLocation] {
        try await cardRequestValue { try await $0.electricityLocations(under: parent) }
    }

    func cardRead<Value: Sendable>(_ kind: WUSTOperation, _ query: (CampusCardClient) async throws -> Value) async throws -> Value {
        try await kind.perform { try await self.cardRequestValue(query) }
    }

    func cardRequestValue<Value: Sendable>(_ operation: (CampusCardClient) async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        guard let client, !expired, !closed else { throw CampusCardError.loginRequired }
        let current = generation
        do {
            let value = try await operation(client)
            try Task.checkCancellation()
            guard current == generation else { throw CancellationError() }
            return value
        } catch {
            guard current == generation else { throw CancellationError() }
            if isAccessExpired(error) { handleExpiry() }
            throw error
        }
    }

    // Called only by a confirmation action. Recovery never receives the operation.
    func submitCardChange(_ operation: (CampusCardClient) async throws -> Void) async throws {
        guard !submittingCardChange, !restoring else { throw CancellationError() }
        submittingCardChange = true
        defer { submittingCardChange = false }
        try await cardRequestValue(operation)
    }

    /// The picker supplies the confirmed target only after an explicit confirmation.
    /// Neither refresh nor automatic sign-in can reach the binding request.
    func select(_ meters: MeterSelection<CampusElectricityLocation>, confirmed: CampusElectricityLocation?) {
        guard let client, canEditMeters, let primary = meters.primary else { return }
        let changesDefault = primary.id != selection.primary?.id
        guard !changesDefault || confirmed?.id == primary.id else { return }
        meterNotice = nil
        savingDefault = changesDefault
        meterRequest = Task {
            defer {
                if !Task.isCancelled {
                    savingDefault = false
                    meterRequest = nil
                }
            }
            if changesDefault {
                do {
                    try Task.checkCancellation()
                    try await client.bindElectricity(at: primary)
                    try Task.checkCancellation()
                } catch {
                    guard !Task.isCancelled else { return }
                    savingDefault = false
                    if isAccessExpired(error) {
                        handleExpiry()
                    } else if WUSTOperation.cardChange.failure(for: error).recovery == .checkResult || error is CancellationError {
                        // Only reconcile by reading. Never retry an uncertain write.
                        await readDefault(client, reconciling: meters)
                    } else {
                        meterNotice = message(for: error)
                    }
                    return
                }
                savingDefault = false
            }
            await showMeters(meters, using: client, edited: true)
        }
    }

    private func restoreMeterCards() {
        guard !item.studentID.isEmpty else { return }
        do {
            guard let data = try CampusMeterPreferences.item(for: item.studentID).read() else { return }
            let saved = try JSONDecoder().decode(CampusMeterPreferences.self, from: data)
            guard saved.account == account else { return }
            preferences = saved
            needsNewLocations = true
            summary.meters = [saved.primary, saved.additional].compactMap { bookmark in
                bookmark.map { CampusCardResult.Meter(address: $0.address) }
            }
        } catch {
            meterNotice = String(localized: "未能读取本机电表选择，请稍后刷新。")
        }
    }

    func receivedHistory(_ history: MeterHistory) {
        historyRevision += 1
        guard account == history.account else { return }
        for index in summary.meters.indices where summary.meters[index].history?.meter == history.meter {
            summary.meters[index].history = history
        }
    }

    func receivedMeters(_ saved: CampusMeterPreferences) {
        guard !closed, saved.account == account else { return }
        MeterHistory.reconcile(item.studentID, keeping: saved)
        preferences = saved
        needsNewLocations = true
        if visible && signedIn && !expired && !loading && !restoring { refresh() }
    }

    private func saveMeterCards(_ meters: MeterSelection<CampusElectricityLocation>, edited: Bool) {
        guard !item.studentID.isEmpty else { return }
        let additional = meters.additional?.last?.bookmark
        let changed = edited && preferences?.additional != additional
        let firstRead = preferences == nil
        let next = meters.primary?.bookmark.map {
            CampusMeterPreferences(account: account, primary: $0, additional: additional,
                                   additionalModifiedAt: changed ? .now : preferences?.additionalModifiedAt)
        }
        guard next != preferences else { return }
        do {
            let store = CampusMeterPreferences.item(for: item.studentID)
            if let next { try store.write(JSONEncoder().encode(next)) }
            else { try store.remove() }
            MeterHistory.reconcile(item.studentID, keeping: next)
            preferences = next
            if next != nil { MeterHistory.schedule() }
            if syncEnabled && next != nil && (changed || firstRead) { onMeterChange?() }
        } catch {
            meterNotice = String(localized: "未能保存电表选择，下次打开时可能需要重新选择。")
        }
    }

    private func readDefault(_ client: CampusCardClient,
                             reconciling proposed: MeterSelection<CampusElectricityLocation>? = nil) async {
        do {
            let path = try await client.defaultElectricityPath()
            try Task.checkCancellation()
            var extra = selection.additional
            if let proposed {
                if path.last?.id == proposed.primary?.id {
                    extra = proposed.additional
                } else {
                    meterNotice = String(localized: "默认电表未更改，已显示学校当前设置。")
                }
            }
            if needsNewLocations, preferences != nil { extra = nil }
            // Only publish into an existing slot for the same saved primary. A changed
            // school binding must go through saveMeterCards before recording history.
            let early = needsNewLocations && proposed == nil && preferences?.additional != nil
                && preferences?.primary == path.last?.bookmark && path.last?.isMeter == true
                && summary.meters.first?.address == path.last?.address
            async let primaryRead: Void = loadPrimaryIfNeeded(client, at: early ? path.last : nil)
            if needsNewLocations, let primary = path.last, primary.isMeter,
               let bookmark = preferences?.additional ?? extra?.last?.bookmark {
                do {
                    extra = try await client.electricityPath(for: bookmark, alongside: primary)
                } catch where WUSTOperation.cardQuery.failure(for: error).code == .input {
                    extra = nil
                    meterNotice = String(localized: "未能恢复手动添加的电表，请重新选择。")
                }
                try Task.checkCancellation()
            }
            needsNewLocations = false
            defaultKnown = true
            await showMeters(.init(defaultPath: path, additional: extra), using: client,
                             edited: proposed != nil && proposed?.primary?.id == path.last?.id, primaryStarted: early)
            await primaryRead
        } catch {
            guard !Task.isCancelled else { return }
            if isAccessExpired(error) { handleExpiry(); return }
            defaultKnown = false
            let issue = proposed == nil ? message(for: error) : CampusCardError.bindingUnconfirmed.localizedDescription
            if summary.meters.first?.address == nil {
                summary.meters = [.init(error: issue, loading: false)]
            } else {
                meterNotice = issue
                for index in summary.meters.indices where summary.meters[index].loading {
                    summary.meters[index].loading = false
                    summary.meters[index].error = issue
                }
            }
        }
    }

    private func loadPrimaryIfNeeded(_ client: CampusCardClient, at location: CampusElectricityLocation?) async {
        if let location { await loadMeter(client, at: location, index: 0) }
    }

    private func showMeters(_ meters: MeterSelection<CampusElectricityLocation>, using client: CampusCardClient,
                            edited: Bool, primaryStarted: Bool = false) async {
        guard !Task.isCancelled else { return }
        let previous = selection
        let readings = summary.meters
        saveMeterCards(meters, edited: edited)
        selection = meters
        guard let primary = meters.primary else {
            summary.meters = [.init(error: String(localized: "尚未绑定电表，请选择第一块电表作为学校默认电表。"), loading: false)]
            return
        }
        summary.meters = meters.paths.enumerated().map { index, path in
            if primaryStarted && index == 0 { return readings[0] }
            if let index = previous.paths.firstIndex(where: { $0.last?.bookmark == path.last?.bookmark }),
               readings.indices.contains(index) { return readings[index] }
            return .init(address: path.last?.address)
        }
        async let first: Void = loadPrimaryIfNeeded(client, at: primaryStarted ? nil : primary)
        if let second = meters.additional?.last {
            await loadMeter(client, at: second, index: 1)
        }
        await first
    }

    // Only consult history on failure. Never copy old values into live payment
    // or balance fields, and never identify a meter by its display name alone.
    private func restoreFailedMeterHistory() {
        guard visible, !closed, !item.studentID.isEmpty, let preferences, preferences.account == account,
              summary.meters.contains(where: { $0.error != nil && $0.history == nil && !$0.hasReading }),
              let histories = try? MeterHistory.read(item.studentID) else { return }
        let saved = [preferences.primary, preferences.additional].compactMap { $0 }
        for i in summary.meters.indices {
            let row = summary.meters[i]
            guard row.error != nil, row.history == nil, !row.hasReading else { continue }
            let bookmark = selection.paths.indices.contains(i) ? selection.paths[i].last?.bookmark :
                (saved.indices.contains(i) ? saved[i] : nil)
            guard let bookmark, saved.contains(bookmark), bookmark.address == row.address else { continue }
            summary.meters[i].history = histories.first { $0.account == account && $0.meter == bookmark }
        }
    }

    private func loadMeter(_ client: CampusCardClient, at location: CampusElectricityLocation, index: Int) async {
        do {
            try Task.checkCancellation()
            let reading = try await client.electricity(at: location)
            guard !Task.isCancelled else { return }
            summary.meters[index] = .init(address: reading.address, quantity: reading.quantity, price: reading.price,
                                          balance: reading.balance, estimate: reading.estimatedBalance, loading: false)
            if let meter = location.bookmark, let preferences, preferences.account == account {
                do {
                    summary.meters[index].history = try MeterHistory.record(reading, meter: meter, saved: preferences,
                                                                            studentID: item.studentID)
                    if summary.meters[index].history != nil { onHistoryChange?() }
                } catch {
                    meterNotice = String(localized: "未能保存用电记录")
                }
            }
            if let value = reading.cardBalance { summary.fallback = value }
        } catch {
            guard !Task.isCancelled else { return }
            if isAccessExpired(error) { handleExpiry(); return }
            // 读数已按电表 bookmark 匹配，失败时只更新当前表的状态。
            summary.meters[index].loading = false
            summary.meters[index].error = message(for: error)
        }
    }

    private func isAccessExpired(_ error: Error) -> Bool {
        WUSTOperation.cardQuery.failure(for: error).code == .accessExpired
    }

    private func message(for error: Error) -> String {
        if let cardError = error as? CampusCardError { return cardError.localizedDescription }
        return WUSTOperation.cardQuery.failure(for: error).localizedDescription
    }
}

#if os(iOS)
extension CampusCardSession {
    var watchGrant: WatchSnapshot.CardAccess? {
        // Observe local sign-out and sync changes even when the card page isn't visible.
        _ = generation
        _ = activeRevision
        guard !closed, sync.enabled, !sync.explicitlySignedOut,
              let data = try? item.read(),
              let saved = try? JSONDecoder().decode(CampusCardCredential.self, from: data),
              !saved.account.isEmpty, !signedIn || account == saved.account else { return nil }
        var grant = saved.watchGrant(studentID: studentID)
        let stored = preferences ?? (try? CampusMeterPreferences.item(for: studentID).read())
            .flatMap { try? JSONDecoder().decode(CampusMeterPreferences.self, from: $0) }
        if let stored, stored.account == saved.account {
            grant.setMeters([stored.primary, stored.additional].compactMap { $0 })
        }
        return grant
    }

    func readingForWatch(binding: Data) async -> WatchCardReading? {
        guard watchGrant?.binding == binding, !savingDefault, !submittingCardChange else { return nil }
        balanceOnly = false
        if !restoring && !loading {
            if signedIn && !expired { refresh() } else { restore() }
        }
        await cardRequest?.value
        await meterRequest?.value
        await recovery?.value
        guard !closed, signedIn, !expired, !renewalDeferred, !restoring, !loading,
              watchGrant?.binding == binding, !Task.isCancelled else { return nil }
        let meters = summary.meters.enumerated().compactMap { index, row -> WatchCardReading.Meter? in
            guard defaultKnown, !row.loading, row.error == nil, row.hasReading,
                  selection.paths.indices.contains(index), let bookmark = selection.paths[index].last?.bookmark else { return nil }
            return .init(bookmark: bookmark, quantity: row.quantity, electricity: row.balance ?? row.estimate,
                         estimated: row.balance == nil,
                         depletion: row.history.flatMap {
                             MeterForecast($0.samples, kind: MeterKind($0.meter.address))?.depletion
                         })
        }
        let balance = summary.cardError == nil ? summary.card : nil
        guard balance != nil || !meters.isEmpty else { return nil }
        return WatchCardReading(binding: binding, balance: balance, meters: meters, date: .now)
    }
}
#endif
