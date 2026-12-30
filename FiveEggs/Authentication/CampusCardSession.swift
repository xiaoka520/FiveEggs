import Foundation
import Observation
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
    private var client: CampusCardClient?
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
        return try await challenge.login(account: account, password: password)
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
            try? await activate(client)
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
        if saved.snapshot != nil, let client {
            let renewed: CampusCardClient
            do {
                renewed = try await client.renewed()
            } catch CampusCardError.loginRequired {
                // Only a missing or rejected refresh token permits a password submission.
                guard !Task.isCancelled else { return }
                saved.snapshot = nil
                await recoverWithPassword(saved)
                return
            } catch {
                guard !Task.isCancelled else { return }
                // Keep the refresh token on transport, server and decoding failures.
                expired = false
                renewalDeferred = true
                let issue = String(localized: "查询失败，请稍后重试")
                if summary.displayedCard == nil { summary.cardError = issue }
                for index in summary.meters.indices where summary.meters[index].loading {
                    summary.meters[index].error = issue
                    summary.meters[index].loading = false
                }
                notice = summary.hasReadings ? String(localized: "下方为上次查询结果。") : nil
                return
            }
            guard !Task.isCancelled else { return }
            remember(renewed, using: saved)
            try? await activate(renewed)
            return
        }
        await recoverWithPassword(saved)
    }

    private func remember(_ client: CampusCardClient, using credential: CampusCardCredential) {
        var saved = credential
        saved.snapshot = client.snapshot
        saved.succeeded()
        do { try store(&saved) }
        catch { notice = String(localized: "无法更新本机钥匙串，请重新登录一卡通。") }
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
                let value = try await client.cardBalance()
                guard !Task.isCancelled else { return }
                summary.card = value
                summary.cardError = nil
            } catch {
                guard !Task.isCancelled else { return }
                if error as? CampusCardError == .loginRequired { handleExpiry(); return }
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
            if !Task.isCancelled { meterRequest = nil }
        }
    }

    func locations(under parent: CampusElectricityLocation?) async throws -> [CampusElectricityLocation] {
        try await cardRequestValue { try await $0.electricityLocations(under: parent) }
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
            if error as? CampusCardError == .loginRequired { handleExpiry() }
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
                    if error as? CampusCardError == .loginRequired {
                        handleExpiry()
                    } else if error as? CampusCardError == .bindingUnconfirmed || error is CancellationError {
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
            if needsNewLocations, !path.isEmpty,
               let bookmark = preferences?.additional ?? extra?.last?.bookmark {
                do {
                    extra = try await client.electricityPath(for: bookmark)
                } catch CampusCardError.invalidSelection {
                    extra = nil
                    meterNotice = String(localized: "未能恢复手动添加的电表，请重新选择。")
                }
                try Task.checkCancellation()
            }
            needsNewLocations = false
            defaultKnown = true
            await showMeters(.init(defaultPath: path, additional: extra), using: client,
                             edited: proposed != nil && proposed?.primary?.id == path.last?.id)
        } catch {
            guard !Task.isCancelled else { return }
            if error as? CampusCardError == .loginRequired { handleExpiry(); return }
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

    private func showMeters(_ meters: MeterSelection<CampusElectricityLocation>, using client: CampusCardClient,
                            edited: Bool) async {
        guard !Task.isCancelled else { return }
        let previous = selection
        let readings = summary.meters
        saveMeterCards(meters, edited: edited)
        selection = meters
        guard let primary = meters.primary else {
            summary.meters = [.init(error: String(localized: "尚未绑定电表，请选择第一块电表作为学校默认电表。"), loading: false)]
            return
        }
        summary.meters = meters.paths.map { path in
            if let index = previous.paths.firstIndex(where: { $0.last?.bookmark == path.last?.bookmark }),
               readings.indices.contains(index) { return readings[index] }
            return .init(address: path.last?.address)
        }
        async let first: Void = loadMeter(client, at: primary, index: 0)
        if let second = meters.additional?.last {
            await loadMeter(client, at: second, index: 1)
        }
        await first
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
            if error as? CampusCardError == .loginRequired { handleExpiry(); return }
            // 读数已按电表 bookmark 匹配，失败时只更新当前表的状态。
            summary.meters[index].loading = false
            summary.meters[index].error = message(for: error)
        }
    }

    private func message(for error: Error) -> String {
        return (error as? CampusCardError)?.localizedDescription ?? String(localized: "查询失败，请稍后重试")
    }
}
