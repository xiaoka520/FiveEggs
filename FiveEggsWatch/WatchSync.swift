import Foundation
import Observation
import WatchConnectivity

@MainActor
@Observable
final class WatchSync: NSObject, WCSessionDelegate {
    private let connection = WCSession.default
    private let cache = URL.applicationSupportDirectory.appending(path: "CompanionSnapshot.json")
    @ObservationIgnored private var academic: WatchAcademicSession?
    @ObservationIgnored private var directRefresh: Task<Void, Never>?
    @ObservationIgnored private var cardTask: Task<Void, Never>?
    private let cardCache = LearningItem(service: "watch.card.reading", studentID: "current", cloud: false)
    private(set) var reading: WatchCardReading?
    private(set) var cardBusy = false
    private(set) var cardFailed = false

    func refreshCard(manual: Bool) {
        guard !cardBusy, connection.activationState == .activated else { return }
        if let latest = connection.receivedApplicationContext[WatchSnapshot.contextKey] as? Data { receive(latest) }
        guard let current = snapshot, let grant = current.cardAccess,
              manual || (connection.isReachable && Date.now.timeIntervalSince(reading?.date ?? .distantPast) > 300) else { return }
        cardBusy = true
        cardFailed = false
        cardTask = Task {
            defer { if !Task.isCancelled { cardBusy = false; cardTask = nil } }
            do {
                let result = try await WatchCardSession.fetch(current, grant: grant, manual: manual, previous: reading)
                try Task.checkCancellation()
                guard snapshot?.cardAccess?.binding == result.binding else { return }
                reading = result
                try? cardCache.write(JSONEncoder().encode(result))
            } catch {
                if !Task.isCancelled { cardFailed = true }
            }
        }
    }

    private var lastRequestAt = Date.distantPast
    /// 每次启动后的第一次同步不受节流限制，保证打开 App 就能拿到最新数据。
    private var needsLaunchRefresh = true
    private var pendingManualRefresh = false
    private(set) var snapshot: WatchSnapshot?
    private(set) var refreshMessage: String?

    override init() {
        super.init()
        if let data = try? Data(contentsOf: cache) { snapshot = try? JSONDecoder().decode(WatchSnapshot.self, from: data) }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--watch-preview") {
            snapshot = .preview
            let meters = snapshot?.cardAccess?.meters.map {
                WatchCardReading.Meter(bookmark: $0, quantity: 62.07, electricity: 35.38, estimated: true,
                                       depletion: .now.addingTimeInterval(8.9 * 86400))
            } ?? []
            reading = WatchCardReading(binding: Data(), balance: 86.50, meters: meters, date: .now)
            return
        }
        #endif
        if let data = try? cardCache.read(),
           let cached = try? JSONDecoder().decode(WatchCardReading.self, from: data),
           cached.binding == snapshot?.cardAccess?.binding { reading = cached }
        CampusWidgetStore.publish(snapshot?.content)
        if WCSession.isSupported() {
            connection.delegate = self
            connection.activate()
        }
    }

    func requestRefresh(manual: Bool = false) {
        guard WCSession.isSupported() else { return }
        guard connection.activationState == .activated else {
            if manual {
                pendingManualRefresh = true
                refreshMessage = String(localized: "正在连接 iPhone")
            }
            return
        }
        guard directRefresh == nil else { return }
        if let latest = connection.receivedApplicationContext[WatchSnapshot.contextKey] as? Data {
            receive(latest)
        }
        let launchRefresh = needsLaunchRefresh
        let automaticInterval: TimeInterval = ProcessInfo.processInfo.isLowPowerModeEnabled ? 15 * 60 : 5 * 60
        guard launchRefresh || Date.now.timeIntervalSince(lastRequestAt) >= (manual ? 5 : automaticInterval) else { return }
        needsLaunchRefresh = false

        // An automatic wake must never submit a Watch login. Prefer the phone when reachable.
        if let current = snapshot, let content = current.content,
           let access = current.directAccess(manual: manual, reachable: connection.isReachable,
                                             pending: connection.hasContentPending,
                                             context: connection.receivedApplicationContext[WatchSnapshot.contextKey] as? Data) {
            refreshDirectly(current, content: content, access: access)
            return
        }
        requestPhone(manual: manual)
    }

    private func refreshDirectly(_ original: WatchSnapshot, content: WatchSnapshot.Content,
                                 access: WatchSnapshot.AcademicAccess) {
        let session = academic ?? WatchAcademicSession(fingerprint: access.binding)
        academic = session
        lastRequestAt = .now
        refreshMessage = String(localized: "正在刷新课表和考试")
        directRefresh = Task {
            defer { if !Task.isCancelled { directRefresh = nil } }
            do {
                let fresh = try await session.refresh(content, access: access)
                try Task.checkCancellation()
                guard snapshot?.sentAt == original.sentAt, !connection.hasContentPending else {
                    refreshMessage = nil
                    return
                }
                // Keep the phone's revision so a later revocation always wins.
                let next = WatchSnapshot(ticketColor: original.ticketColor, cardAccess: original.cardAccess, academicAccess: access,
                                         academicRefreshAt: .now, sentAt: original.sentAt, content: fresh)
                save(next, data: try JSONEncoder().encode(next))
            } catch {
                guard !Task.isCancelled else { return }
                requestPhone(manual: true)
            }
        }
    }

    private func requestPhone(manual: Bool) {
        let request: [String: Any] = [
            WatchSnapshot.refreshKey: UUID().uuidString,
            WatchSnapshot.manualKey: manual,
        ]
        do {
            try connection.updateApplicationContext(request)
            lastRequestAt = .now
            if manual { refreshMessage = connection.isReachable ? String(localized: "已请求 iPhone 刷新") : String(localized: "连接 iPhone 后刷新") }
        } catch {
            if manual { refreshMessage = String(localized: "暂时无法发起同步") }
        }
        if connection.isReachable {
            // An interactive message from a Watch app can wake the paired iPhone app.
            connection.sendMessage(request, replyHandler: nil, errorHandler: nil)
        }
    }

    func processBackgroundDelivery() async {
        for _ in 0..<25 {
            if connection.activationState == .activated, !connection.hasContentPending {
                if let data = connection.receivedApplicationContext[WatchSnapshot.contextKey] as? Data { receive(data) }
                return
            }
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
        }
    }

    private func receive(_ data: Data) {
        guard let incoming = try? JSONDecoder().decode(WatchSnapshot.self, from: data),
              snapshot.map({ incoming.sentAt > $0.sentAt }) ?? true else { return }
        if snapshot?.cardAccess?.binding != incoming.cardAccess?.binding || incoming.content == nil {
            cardTask?.cancel()
            cardTask = nil
            cardBusy = false
            cardFailed = false
            reading = nil
            try? cardCache.remove()
        }
        directRefresh?.cancel()
        directRefresh = nil
        if let previous = snapshot?.academicAccess, previous.binding != incoming.academicAccess?.binding {
            (academic ?? WatchAcademicSession(fingerprint: previous.binding)).revoke()
            academic = nil
        }
        save(incoming, data: data)
    }

    private func save(_ incoming: WatchSnapshot, data: Data) {
        try? FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try data.write(to: cache, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            if incoming.content == nil { try? FileManager.default.removeItem(at: cache) }
        }
        snapshot = incoming
        CampusWidgetStore.publish(incoming.content)
        refreshMessage = nil
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        guard state == .activated else { return }
        let data = session.receivedApplicationContext[WatchSnapshot.contextKey] as? Data
        Task { @MainActor in
            if let data { receive(data) }
            let manual = pendingManualRefresh
            pendingManualRefresh = false
            requestRefresh(manual: manual)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        guard let data = context[WatchSnapshot.contextKey] as? Data else { return }
        Task { @MainActor in receive(data) }
    }
}
