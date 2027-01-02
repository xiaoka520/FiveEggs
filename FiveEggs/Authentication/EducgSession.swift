import CryptoKit
import Foundation
import Observation
import WUSTFoundation

/// Serialize only local model work. Fetching challenges and submitting credentials stay independent.
@MainActor
final class CaptchaModelQueue {
    static let shared = CaptchaModelQueue()
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func recognize(_ work: @MainActor () async throws -> String) async throws -> String {
        try Task.checkCancellation()
        if busy {
            await withCheckedContinuation { waiting.append($0) }
        } else {
            busy = true
        }
        defer {
            if waiting.isEmpty { busy = false }
            else { waiting.removeFirst().resume() }
        }
        try Task.checkCancellation()
        return try await work()
    }
}

nonisolated struct EducgTaskCache {
    struct Entry: Codable {
        let tasks: [EducgTask]
        let fetchedAt: Date
        // Older versions only read main.jsp. Keep any old cards available offline,
        // but never let an incomplete snapshot suppress the first panel refresh.
        private let includesPanels: Bool?

        init(tasks: [EducgTask], fetchedAt: Date) {
            self.tasks = tasks
            self.fetchedAt = fetchedAt
            includesPanels = true
        }

        var freshnessDate: Date? { includesPanels == true ? fetchedAt : nil }
        var canDisplay: Bool { includesPanels == true || !tasks.isEmpty }
    }

    private let identity: Data
    private let file: URL

    init(studentID: String, account: String) {
        identity = Data("educg.\(studentID.utf8.count).\(studentID).\(account)".utf8)
        let hash = SHA256.hash(data: identity).map { String(format: "%02x", $0) }.joined()
        file = URL.cachesDirectory.appending(path: "educg-\(hash)")
    }

    func read() throws -> Entry? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let data = try AccountDataVault.open(Data(contentsOf: file), authenticating: identity)
        let entry = try JSONDecoder().decode(Entry.self, from: data)
        return entry.canDisplay ? entry : nil
    }

    func write(_ entry: Entry) throws {
        let data = try AccountDataVault.seal(JSONEncoder().encode(entry), authenticating: identity)
        try data.write(to: file, options: .atomic)
    }

    func clear() throws {
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }
}

@MainActor @Observable
final class EducgSession {
    private let store: EducgSessionStore
    private var client: EducgClient?
    private var snapshot: EducgSessionSnapshot?
    private(set) var entry: EducgTaskCache.Entry?
    private(set) var failure: String?
    private(set) var storageFailure = false
    private(set) var expired = false
    private(set) var loading = false
    @ObservationIgnored private var request: LearningRequest?
    @ObservationIgnored private var closed = false

    private let renew: @MainActor (String, String) async throws -> EducgClient

    init(studentID: String, renew: @escaping @MainActor (String, String) async throws -> EducgClient = EducgSession.authenticate) {
        store = EducgSessionStore(studentID: studentID)
        self.renew = renew
    }

    var connected: Bool { snapshot != nil && !expired }
    private var cache: EducgTaskCache? {
        snapshot?.account.map { EducgTaskCache(studentID: store.studentID, account: $0) }
    }

    // A keychain change can arrive while a restore or a task fetch is in flight.
    @discardableResult
    func reloadIfChanged() -> Bool {
        guard !closed else { return false }
        do {
            guard try !store.matches(snapshot) else { return false }
            LearningLoginRetry.log("educg", "snapshotChanged")
            // A missing snapshot alone does not revoke this device's saved login.
            if !LearningSync(studentID: store.studentID).syncsRenewal, let incoming = try store.read()?.account,
               let saved = try store.renewalCredential(), incoming != saved.account {
                try store.revokeRenewal()
            }
        } catch {
            storageFailure = true
            return true
        }
        clearTasks()
        closeConnection()
        prepareLogin()
        return true
    }

    func resumeLogin() {
        guard !reloadIfChanged(), !expired, snapshot == nil, !loading, !closed else { return }
        storageFailure = false
        prepareLogin()
    }

    func prepareLogin() {
        guard !closed, !loading, snapshot == nil else { return }
        do {
            snapshot = try store.read()
            if snapshot != nil {
                start(restoreOnly: true)
            } else if let saved = try store.renewalCredential() {
                start(restoreOnly: true, fallbackAccount: saved.account)
            } else { LearningLoginRetry.log("educg", "noSavedLogin") }
        } catch {
            LearningLoginRetry.log("educg", "storageFailed", error: error)
            storageFailure = true
        }
    }

    static func authenticate(account: String, password: String) async throws -> EducgClient {
        try Task.checkCancellation()
        let challenge = try await EducgLogin.prepare(account: account)
        try Task.checkCancellation()
        let code = try await suggestedCode(for: challenge)
        try Task.checkCancellation()
        let client = try await challenge.login(password: password, captchaCode: code)
        try Task.checkCancellation()
        return client
    }

    static func suggestedCode(for challenge: EducgLogin) async throws -> String {
        let code: String
        if challenge.requiresCaptcha {
            LearningLoginRetry.log("educg", "imageChallenge")
            code = try await CaptchaModelQueue.shared.recognize {
                try await Task.detached(priority: .userInitiated) {
                    try EducgCaptchaRecognizer().recognize(imageData: challenge.captchaImage).code
                }.value
            }
        } else {
            LearningLoginRetry.log("educg", "studentFormWithoutImage")
            code = ""
        }
        return code
    }

    func signIn(_ candidate: EducgClient, renewalPassword: String?) {
        LearningLoginRetry.log("educg", renewalPassword == nil ? "manualWithoutRenewal" : "manualWithRenewal")
        guard !closed, !connected, let account = candidate.account, !account.isEmpty else { return }
        if loading || snapshot?.account != candidate.account { clearTasks() }
        failure = nil
        client = candidate
        expired = false
        storageFailure = false
        do { try store.setRenewal(account: account, password: renewalPassword) }
        catch {
            LearningLoginRetry.log("educg", "storageFailed", error: error)
            storageFailure = true
        }
        persist(candidate)
        if !ProcessInfo.processInfo.isLowPowerModeEnabled { start() }
    }

    private func persist(_ client: EducgClient) {
        let value = client.sessionSnapshot()
        snapshot = value
        do { try store.save(value) }
        catch {
            LearningLoginRetry.log("educg", "storageFailed", error: error)
            storageFailure = true
        }
    }

    func waitForPreload() async { await request?.task.value }

    func refresh(force: Bool = false, preload: Bool = false) async {
        while let request {
            guard await request.needsFetchAfterJoining() else { return }
        }
        guard !Task.isCancelled, connected, !closed else { return }
        if preload && (ProcessInfo.processInfo.isLowPowerModeEnabled || failure != nil) { return }
        if !force && LearningPreloader.isFresh(entry?.freshnessDate) { return }
        start()
        await request?.task.value
    }

    private func start(restoreOnly: Bool = false, fallbackAccount: String? = nil) {
        guard !loading, let account = snapshot?.account ?? fallbackAccount else { return }
        loading = true
        failure = nil
        request = LearningRequest(restoreOnly: restoreOnly, task: Task {
            defer {
                if !Task.isCancelled { loading = false; request = nil }
            }
            do {
                if restoreOnly, entry == nil, let cache {
                    let cached = await LearningRequest.cached { try cache.read() }
                    try Task.checkCancellation()
                    guard !closed, !reloadIfChanged() else { return }
                    entry = cached
                }
                LearningLoginRetry.log("educg", restoreOnly ? "restore" : "refresh")
                var tasks: [EducgTask]?
                do {
                    if client == nil {
                        guard let snapshot else { throw EducgError.loginRequired }
                        LearningLoginRetry.log("educg", "snapshotRestoreStarted")
                        let restored = try await EducgClient.restoreSession(snapshot)
                        try Task.checkCancellation()
                        guard !reloadIfChanged() else { return }
                        guard let restored else { throw EducgError.loginRequired }
                        client = restored
                        LearningLoginRetry.log("educg", "snapshotRestored")
                        persist(restored)
                    }
                    #if DEBUG
                    if !restoreOnly { StartupTraffic.mark("EducgTasks") }
                    #endif
                    if !restoreOnly { tasks = try await client?.fetchCourseTasks() }
                } catch where WUSTOperation.educgLogin.failure(for: error).code == .expired {
                    LearningLoginRetry.log("educg", "loginRequired")
                    try Task.checkCancellation()
                    guard !reloadIfChanged() else { return }
                    client = nil
                    guard let password = try store.renewalPassword(for: account) else {
                        LearningLoginRetry.log("educg", "passwordUnavailable")
                        throw EducgError.loginRequired
                    }
                    LearningLoginRetry.log("educg", "renewalStarted")
                    let renewed = try await renew(account, password)
                    try Task.checkCancellation()
                    guard !reloadIfChanged(), renewed.account == account,
                          try store.renewalPassword(for: account) == password else { return }
                    expired = false
                    client = renewed
                    LearningLoginRetry.log("educg", "renewed")
                    persist(renewed)
                    if !restoreOnly { tasks = try await renewed.fetchCourseTasks() }
                }
                try Task.checkCancellation()
                guard let tasks, let client, !reloadIfChanged() else { return }
                let confirmed = try await LearningPreloader.confirmTasks(
                    tasks, populated: entry?.tasks.isEmpty == false, completeEmpty: { $0.isEmpty }
                ) {
                    guard !closed, !reloadIfChanged() else { throw CancellationError() }
                    return try await client.fetchCourseTasks()
                }
                guard !closed, !reloadIfChanged() else { return }
                persist(client)
                LearningLoginRetry.log("educg", "tasksFetched")
                let result = EducgTaskCache.Entry(tasks: confirmed, fetchedAt: .now)
                entry = result
                guard let cache else { return }
                do { try await LearningRequest.write { try cache.write(result) } }
                catch {
                    guard !Task.isCancelled else { return }
                    LearningLoginRetry.log("educg", "storageFailed", error: error)
                    storageFailure = true
                }
            } catch where [.credentials, .invalidImage, .captchaRequired, .challengeExpired].contains(WUSTOperation.educgLogin.failure(for: error).code) {
                LearningLoginRetry.log("educg", "captchaOrLoginFailed")
                // A rejected challenge cannot distinguish a bad code from a bad password.
                // Stop this attempt without modifying the Keychain or the task cache.
                guard !Task.isCancelled, !reloadIfChanged() else { return }
                client = nil
                expired = true
                failure = String(localized: "希冀自动验证失败，请重试。")
            } catch where WUSTOperation.educgLogin.failure(for: error).code == .expired {
                LearningLoginRetry.log("educg", "loginRequired")
                guard !Task.isCancelled, !reloadIfChanged() else { return }
                client = nil
                self.snapshot = nil
                expired = true
                do { try store.removeSnapshot() }
                catch {
                    LearningLoginRetry.log("educg", "storageFailed", error: error)
                    storageFailure = true
                }
                entry = nil
            } catch {
                LearningLoginRetry.log("educg", "failed", error: error)
                if !Task.isCancelled, !campusReadCancelled(error) {
                    failure = campusErrorMessage(WUSTOperation.educgTasks.failure(for: error))
                }
            }
        })
    }

    func clearTasks() {
        request?.task.cancel()
        request = nil
        loading = false
        entry = nil
        do { try LearningRequest.clear { try cache?.clear() } }
        catch {
            LearningLoginRetry.log("educg", "storageFailed", error: error)
            storageFailure = true
        }
    }

    func signOut() {
        LearningLoginRetry.log("educg", "signOut")
        storageFailure = false
        do {
            if try store.read() != nil, reloadIfChanged() { return }
        } catch {
            LearningLoginRetry.log("educg", "storageFailed", error: error)
            storageFailure = true; return
        }
        clearTasks()
        do { try store.remove() }
        catch {
            LearningLoginRetry.log("educg", "storageFailed", error: error)
            storageFailure = true
        }
        closeConnection()
    }

    private func closeConnection() {
        client = nil
        snapshot = nil
        expired = false
        failure = nil
        entry = nil
    }

    func close() {
        closed = true
        request?.task.cancel()
        request = nil
        loading = false
        closeConnection()
    }
}
