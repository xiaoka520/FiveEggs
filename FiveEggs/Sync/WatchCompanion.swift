#if os(iOS)
import Combine
import Observation
import OSLog
import UIKit
import SwiftUI
import WatchConnectivity

@MainActor
final class WatchCompanion: NSObject, WCSessionDelegate, ObservableObject {
    @Published private(set) var isPaired = false
    private let connection = WCSession.default
    private let logger = Logger(subsystem: "top.listfx.FiveEggs", category: "WatchCompanion")
    private let loadAccount: () -> Void
    private var source: CompanionDataSource?
    private var isAccountLoaded = false
    private var observationID = UUID()
    private let lastRequestKey = "watchLastHandledRefreshRequest"
    private var lastSentAt = Date.distantPast
    private var refreshTask: Task<Void, Never>?
    private var backgroundActivity = UIBackgroundTaskIdentifier.invalid
    private var forceNextPublish = false

    init(loadAccount: @escaping () -> Void) {
        self.loadAccount = loadAccount
        super.init()
        if WCSession.isSupported() {
            NotificationCenter.default.addObserver(self, selector: #selector(passkeyChanged),
                                                   name: SchoolPasskey.watchPolicyChanged, object: nil)
            connection.delegate = self
            connection.activate()
        }
    }

    @objc nonisolated private func passkeyChanged(_ notification: Notification) {
        Task { @MainActor [weak self] in self?.republish() }
    }

    func setSource(_ source: CompanionDataSource?) {
        observationID = UUID()
        refreshTask?.cancel()
        refreshTask = nil
        endBackgroundActivity()
        forceNextPublish = false
        self.source = source
        isAccountLoaded = true
        observeChanges(observationID)
    }

    func refreshWhenActive() {
        publish(source?.content)
        startRefresh(manual: false)
    }

    func republish() {
        publish(source?.content)
    }

    private func observeChanges(_ id: UUID) {
        guard id == observationID else { return }
        let content = withObservationTracking {
            _ = source?.watchCard?.watchGrant
            return source?.content
        } onChange: { [weak self] in
            guard let companion = self else { return }
            Task { @MainActor in companion.observeChanges(id) }
        }
        publish(content)
    }

    private func publish(_ content: WatchSnapshot.Content?, force: Bool = false) {
        guard isAccountLoaded, connection.activationState == .activated,
              connection.isPaired, connection.isWatchAppInstalled else { return }
        let previous = (connection.applicationContext[WatchSnapshot.contextKey] as? Data)
            .flatMap { try? JSONDecoder().decode(WatchSnapshot.self, from: $0) }
        let palette = UserDefaults.standard.string(forKey: AppPalette.storageKey)
            .flatMap(AppPalette.init(rawValue:)) ?? .single
        var environment = EnvironmentValues()
        environment.colorScheme = .dark
        let fill = palette.buttonFill.resolve(in: environment)
        let color = WatchSnapshot.TicketColor(red: fill.red, green: fill.green, blue: fill.blue)
        let access = content == nil ? nil : source?.watchAccess
        let card = content == nil ? nil : source?.watchCard?.watchGrant
        if !force, let previous, previous.content == content, previous.ticketColor == color,
           previous.academicAccess == access, previous.cardAccess == card,
           (access == nil && card == nil) || Date.now.timeIntervalSince(previous.sentAt) < WatchSnapshot.AcademicAccess.validity / 2 { return }
        let sentAt = max(.now, max(lastSentAt, previous?.sentAt ?? .distantPast).addingTimeInterval(0.001))
        do {
            let data = try JSONEncoder().encode(WatchSnapshot(ticketColor: color, cardAccess: card, academicAccess: access,
                                                               sentAt: sentAt, content: content))
            try connection.updateApplicationContext([WatchSnapshot.contextKey: data])
            lastSentAt = sentAt
            AppDebug.log("watch.published force=\(force)")
        } catch {
            logger.error("Could not update the paired watch: \((error as NSError).code, privacy: .public)")
        }
    }

    private func receiveRequest(id: String, manual: Bool) {
        // The interactive message and application context can arrive out of order.
        let defaults = UserDefaults.standard
        let recent = defaults.stringArray(forKey: lastRequestKey)
            ?? defaults.string(forKey: lastRequestKey).map { [$0] } ?? []
        guard UUID(uuidString: id) != nil, !recent.contains(id) else { return }
        loadAccount()
        guard isAccountLoaded else { return }
        defaults.set(Array(recent.suffix(15)) + [id], forKey: lastRequestKey)
        publish(source?.content, force: source == nil)
        startRefresh(manual: manual)
    }

    private func startRefresh(manual: Bool) {
        AppDebug.log("watch.refresh manual=\(manual)")
        guard let source else { return }
        forceNextPublish = forceNextPublish || manual
        guard refreshTask == nil else { return }
        let owner = observationID
        backgroundActivity = UIApplication.shared.beginBackgroundTask(withName: "Refresh Apple Watch data") { [weak self] in
            guard self?.observationID == owner else { return }
            self?.refreshTask?.cancel()
            self?.endBackgroundActivity()
        }
        refreshTask = Task {
            defer {
                if owner == observationID {
                    endBackgroundActivity()
                    refreshTask = nil
                    forceNextPublish = false
                }
            }
            await source.refresh(manual: manual, includesFollowedMachines: connection.activationState == .activated
                                 && connection.isPaired && connection.isWatchAppInstalled)
            guard self.source === source, !Task.isCancelled else { return }
            publish(source.content, force: forceNextPublish)
        }
    }

    private func endBackgroundActivity() {
        guard backgroundActivity != .invalid else { return }
        let activity = backgroundActivity
        backgroundActivity = .invalid
        UIApplication.shared.endBackgroundTask(activity)
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        guard state == .activated else {
            Task { @MainActor in isPaired = false }
            return
        }
        let id = session.receivedApplicationContext[WatchSnapshot.refreshKey] as? String
        let manual = session.receivedApplicationContext[WatchSnapshot.manualKey] as? Bool ?? false
        Task { @MainActor in
            isPaired = connection.activationState == .activated && connection.isPaired
            publish(source?.content)
            if let id { receiveRequest(id: id, manual: manual) }
            if UIApplication.shared.applicationState == .active { refreshWhenActive() }
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {
        Task { @MainActor in isPaired = false }
    }
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in
            isPaired = connection.activationState == .activated && connection.isPaired
            publish(source?.content)
            if UIApplication.shared.applicationState == .active { refreshWhenActive() }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        guard let id = context[WatchSnapshot.refreshKey] as? String else { return }
        let manual = context[WatchSnapshot.manualKey] as? Bool ?? false
        Task { @MainActor in receiveRequest(id: id, manual: manual) }
    }

    // WCSession provides a one-shot callback on its delegate queue. Only the main actor calls it.
    private nonisolated struct CardReply: @unchecked Sendable {
        let send: (Data) -> Void
    }

    // Interactive, read-only response. Tokens rotate via the synchronized Keychain only.
    nonisolated func session(_ session: WCSession, didReceiveMessageData data: Data,
                             replyHandler: @escaping (Data) -> Void) {
        let reply = CardReply(send: replyHandler)
        Task { @MainActor in
            guard data.count == 32 else { reply.send(Data()); return }
            loadAccount()
            let owner = observationID
            let reading = await source?.watchCard?.readingForWatch(binding: data)
            publish(source?.content)
            guard owner == observationID, let reading, source?.watchCard?.watchGrant?.binding == data,
                  let response = try? JSONEncoder().encode(reading) else { reply.send(Data()); return }
            reply.send(response)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        self.session(session, didReceiveApplicationContext: message)
    }
}
#endif
