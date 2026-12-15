import Foundation
import Observation
import WatchConnectivity

@MainActor
@Observable
final class WatchSync: NSObject, WCSessionDelegate {
    private let connection = WCSession.default
    private let cache = URL.applicationSupportDirectory.appending(path: "CompanionSnapshot.json")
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
            return
        }
        #endif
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
        let launchRefresh = needsLaunchRefresh
        guard launchRefresh || Date.now.timeIntervalSince(lastRequestAt) >= (manual ? 5 : 5 * 60) else { return }
        needsLaunchRefresh = false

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
