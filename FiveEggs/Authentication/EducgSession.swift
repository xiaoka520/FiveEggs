import CryptoKit
import Foundation
import Observation
import WUSTFoundation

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
    @ObservationIgnored private var request: Task<Void, Never>?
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
                entry = try? cache?.read()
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
        let code: String
        if challenge.requiresCaptcha {
            LearningLoginRetry.log("educg", "imageChallenge")
            code = try await Task.detached(priority: .userInitiated) {
                try EducgCaptchaRecognizer().recognize(imageData: challenge.captchaImage).code
            }.value
        } else {
            LearningLoginRetry.log("educg", "studentFormWithoutImage")
            code = ""
        }
        try Task.checkCancellation()
        let client = try await challenge.login(password: password, captchaCode: code)
        try Task.checkCancellation()
        return client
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

    func refresh(force: Bool = false, preload: Bool = false) async {
        await request?.value
        guard !Task.isCancelled, connected, !closed else { return }
        if preload && (ProcessInfo.processInfo.isLowPowerModeEnabled || failure != nil) { return }
        if !force && LearningPreloader.isFresh(entry?.freshnessDate) { return }
        start()
        await request?.value
    }

    private func start(restoreOnly: Bool = false, fallbackAccount: String? = nil) {
        guard !loading, let account = snapshot?.account ?? fallbackAccount else { return }
        loading = true
        failure = nil
        request = Task {
            defer {
                if !Task.isCancelled { loading = false; request = nil }
            }
            do {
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
                    if !restoreOnly { tasks = try await client?.fetchCourseTasks() }
                } catch EducgError.loginRequired {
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
                persist(client)
                LearningLoginRetry.log("educg", "tasksFetched")
                let result = EducgTaskCache.Entry(tasks: tasks, fetchedAt: .now)
                entry = result
                do { try cache?.write(result) }
                catch {
                    LearningLoginRetry.log("educg", "storageFailed", error: error)
                    storageFailure = true
                }
            } catch is EducgCaptchaRecognitionError, is EducgLoginError {
                LearningLoginRetry.log("educg", "captchaOrLoginFailed")
                // A rejected challenge cannot distinguish a bad code from a bad password.
                // Stop this attempt without modifying the Keychain or the task cache.
                guard !Task.isCancelled, !reloadIfChanged() else { return }
                client = nil
                expired = true
                failure = String(localized: "希冀自动验证失败，请重试。")
            } catch EducgError.loginRequired {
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
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    func clearTasks() {
        request?.cancel()
        request = nil
        loading = false
        entry = nil
        do { try cache?.clear() }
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
        request?.cancel()
        request = nil
        loading = false
        closeConnection()
    }
}
