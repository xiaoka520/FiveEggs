import CryptoKit
import Foundation
import Observation
import WUSTFoundation

/// Sessions can sync through Keychain. Course results and login consent stay local.
@MainActor @Observable
final class ZhihuishuSession {
    let studentID: String
    private(set) var tasks: [ZhihuishuCourseTask]?
    private(set) var issues: [ZhihuishuCourseTasks.ListIssue] = []
    private(set) var failureDetail: String?
    private(set) var needsLogin = false
    private(set) var loading = false
    private(set) var failed = false
    private(set) var loginFailure: String?
    @ObservationIgnored let loginRetry = LearningLoginRetry(platform: "zhihuishu")
    private(set) var storageFailure = false
    private var client: ZhihuishuClient?
    var isSignedIn: Bool { client != nil && !needsLogin }
    // Opening the page during login upgrades that same request to include tasks.
    @ObservationIgnored private var fetchedAt: Date?
    @ObservationIgnored private var tasksRequested = false
    @ObservationIgnored private var request: Task<Void, Never>?
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var savedSnapshot: ZhihuishuSessionSnapshot?
    @ObservationIgnored private var snapshotPending = false
    @ObservationIgnored private var passwordProvider: (@MainActor () throws -> String?)?
    @ObservationIgnored private let store: ZhihuishuStore

    init(studentID: String) {
        self.studentID = studentID
        store = ZhihuishuStore(studentID: studentID)
    }

    var allowsAutomaticLogin: Bool { store.allowsAutomaticLogin }

    var sync: LearningSync { LearningSync(studentID: studentID) }

    func prepareLogin(password: @escaping @MainActor () throws -> String?) {
        guard !closed, !loading, client == nil else { return }
        passwordProvider = password
        start()
    }

    func preload() async {
        await request?.value
        guard !closed, !Task.isCancelled, !ProcessInfo.processInfo.isLowPowerModeEnabled,
              client != nil, !needsLogin, !failed else { return }
        refreshOnAppear()
        await request?.value
    }

    private func restoreTasks() {
        guard tasks == nil, let rows = try? store.cachedTasks() else { return }
        tasks = rows
        fetchedAt = store.taskDate
    }

    func refreshOnAppear() {
        guard !closed else { return }
        restoreTasks()
        if needsLogin, sync.enabled, (try? store.snapshot()) != nil { needsLogin = false }
        guard !needsLogin else { return }
        if !failed, LearningPreloader.isFresh(fetchedAt) { return }
        refresh()
    }

    func grantAutomaticLogin() {
        guard !closed else { return }
        // A restore can start while the consent sheet is already visible.
        store.allowsAutomaticLogin = true
        LearningLoginRetry.log("zhihuishu", "consentGranted")
        if !loading, client == nil { needsLogin = true }
    }

    #if os(iOS) || os(macOS)
    func signInWithConsent(password: String) async throws {
        if let request {
            await request.value
            try Task.checkCancellation()
            // Avoid repeating an automatic attempt that just failed.
            guard loginFailure == nil else { return }
        }
        guard allowsAutomaticLogin, needsLogin, !closed, !loading, client == nil else { return }
        let candidate = try ZhihuishuClient(studentID: studentID)
        LearningLoginRetry.log("zhihuishu", "passwordLoginStarted")
        try await candidate.loginAutomatically(password: password, hasAcceptedTerms: true)
        try Task.checkCancellation()
        guard !closed, allowsAutomaticLogin, needsLogin, !loading else { await candidate.logout(); return }
        signedIn(candidate)
    }
    #endif

    func signedIn(_ candidate: ZhihuishuClient, password: String? = nil, automaticLogin: Bool = false) {
        guard !closed, candidate.studentID == studentID, !loading else {
            Task { await candidate.logout() }
            return
        }
        client = candidate
        snapshotPending = true
        needsLogin = false
        if ProcessInfo.processInfo.isLowPowerModeEnabled { start() }
        else { refresh() }
        if let password {
            store.allowsAutomaticLogin = automaticLogin
            LearningLoginRetry.log("zhihuishu", automaticLogin ? "manualConsentGranted" : "manualConsentRevoked")
            do {
                try sync.setLocalLogin(.zhihuishu, account: studentID, password: automaticLogin ? password : nil)
                try sync.save(.zhihuishu, account: studentID, password: password)
            }
            catch {
                LearningLoginRetry.log("zhihuishu", "storageFailed", error: error)
                storageFailure = true
            }
        }
    }

    func refresh() {
        guard !closed else { return }
        restoreTasks()
        tasksRequested = true
        if !loading { start() }
    }

    private func automaticLogin() async throws -> ZhihuishuClient? {
        #if os(iOS) || os(macOS)
        try Task.checkCancellation()
        guard allowsAutomaticLogin else {
            LearningLoginRetry.log("zhihuishu", "consentMissing")
            return nil
        }
        guard let secret = try passwordProvider?(), !secret.isEmpty else {
            LearningLoginRetry.log("zhihuishu", "passwordUnavailable")
            return nil
        }
        let candidate = try ZhihuishuClient(studentID: studentID)
        do {
            LearningLoginRetry.log("zhihuishu", "passwordLoginStarted")
            try await candidate.loginAutomatically(password: secret, hasAcceptedTerms: true)
        } catch let error as URLError {
            throw error
        } catch {
            try Task.checkCancellation()
            LearningLoginRetry.log("zhihuishu", "automaticLoginFailed", error: error)
            loginFailure = campusErrorMessage(error)
            return nil
        }
        try Task.checkCancellation()
        guard allowsAutomaticLogin else { return nil }
        return candidate
        #else
        return nil
        #endif
    }

    private func saveSession(_ candidate: ZhihuishuClient, renewing: Bool) async throws {
        let snapshot = try await candidate.sessionSnapshot()
        try Task.checkCancellation()
        if renewing && sync.enabled {
            let unchanged = try savedSnapshot == nil ? store.snapshot() == nil : store.matches(savedSnapshot)
            guard unchanged else {
                client = nil
                savedSnapshot = nil
                snapshotPending = false
                needsLogin = true
                return
            }
        }
        do {
            try store.save(snapshot)
            savedSnapshot = snapshot
            snapshotPending = false
        } catch {
            LearningLoginRetry.log("zhihuishu", "storageFailed", error: error)
            storageFailure = true
        }
    }

    private func start() {
        loginRetry.cancel()
        loginFailure = nil
        let restoring = client == nil
        if restoring { LearningLoginRetry.log("zhihuishu", "restore") }
        else { LearningLoginRetry.log("zhihuishu", "refresh") }
        loading = true
        failed = false
        failureDetail = nil
        storageFailure = false
        request = Task { [self] in
            defer { if !Task.isCancelled { loading = false; request = nil; tasksRequested = false } }
            defer {
                if restoring, !Task.isCancelled {
                    if client != nil { LearningLoginRetry.log("zhihuishu", "connected") }
                    else if !failed { LearningLoginRetry.log("zhihuishu", "manualLoginRequired") }
                }
            }
            do {
                if sync.enabled, let savedSnapshot, try !store.matches(savedSnapshot) {
                    client = nil
                    self.savedSnapshot = nil
                }
                if client == nil, let snapshot = try store.snapshot(), snapshot.studentID == studentID {
                    savedSnapshot = snapshot
                    let candidate = try ZhihuishuClient(studentID: studentID)
                    LearningLoginRetry.log("zhihuishu", "snapshotRestoreStarted")
                    let restored = try await candidate.restoreSession(snapshot)
                    try Task.checkCancellation()
                    LearningLoginRetry.log("zhihuishu", restored ? "snapshotRestored" : "snapshotExpired")
                    if restored { client = candidate }
                    else { discardSession(explicit: false) }
                }
                let needsPassword = client == nil
                if needsPassword {
                    client = try await automaticLogin()
                    snapshotPending = client != nil
                }
                guard let client else { needsLogin = true; return }
                needsLogin = false
                let newLogin = snapshotPending
                if snapshotPending { try await saveSession(client, renewing: needsPassword) }
                guard self.client != nil, tasksRequested else { return }
                let result: ZhihuishuCourseTasks
                do {
                    result = try await client.fetchCourseTasks()
                } catch ZhihuishuLoginError.additionalVerificationRequired {
                    LearningLoginRetry.log("zhihuishu", "verificationRequired")
                    try Task.checkCancellation()
                    // A fresh login asking for verification needs the user. Do not loop.
                    guard !newLogin, !needsPassword,
                          try !sync.enabled || store.matches(savedSnapshot),
                          let renewed = try await automaticLogin() else {
                        throw ZhihuishuLoginError.additionalVerificationRequired
                    }
                    self.client = renewed
                    snapshotPending = true
                    try await saveSession(renewed, renewing: true)
                    guard self.client != nil else { return }
                    result = try await renewed.fetchCourseTasks()
                }
                try Task.checkCancellation()
                let rows = result.exams + result.assignments
                LearningLoginRetry.log("zhihuishu", "tasksFetched")
                fetchedAt = result.missingLists.isEmpty ? .now : nil
                tasks = rows
                issues = result.issues
                do { try store.cache(rows, missing: result.missingLists) }
                catch {
                    LearningLoginRetry.log("zhihuishu", "storageFailed", error: error)
                    storageFailure = true
                }
            } catch {
                guard !Task.isCancelled else { return }
                LearningLoginRetry.log("zhihuishu", "requestFailed", error: error)
                if restoring, client == nil {
                    LearningLoginRetry.log("zhihuishu", "failed", error: error)
                    loginFailure = campusErrorMessage(error)
                    loginRetry.failed(error) { [weak self] in
                        guard let self, !self.closed, !self.loading, !self.needsLogin, self.client == nil else { return }
                        self.tasksRequested = !ProcessInfo.processInfo.isLowPowerModeEnabled
                        self.start()
                    }
                }
                if case ZhihuishuLoginError.additionalVerificationRequired = error {
                    invalidateSession()
                } else {
                    if error is ZhihuishuCourseError || error is ZhihuishuListFailure {
                        failureDetail = campusErrorMessage(error)
                    }
                    failed = true
                }
            }
        }
    }

    private func stopRefresh() {
        loginRetry.cancel()
        loginFailure = nil
        tasksRequested = false
        request?.cancel()
        request = nil
        loading = false
        failed = false
        failureDetail = nil
    }

    func clearTasks() {
        stopRefresh()
        tasks = nil
        fetchedAt = nil
        issues = []
        storageFailure = !store.clearTasks()
    }

    private func revokeAutomaticLogin() {
        LearningLoginRetry.log("zhihuishu", "consentRevoked")
        store.allowsAutomaticLogin = false
        do { try sync.setLocalLogin(.zhihuishu, account: studentID, password: nil) }
        catch {
            LearningLoginRetry.log("zhihuishu", "storageFailed", error: error)
            storageFailure = true
        }
    }

    func signOut() {
        LearningLoginRetry.log("zhihuishu", "signOut")
        revokeAutomaticLogin()
        clearTasks()
        invalidateSession(explicit: true)
        do { try sync.deletePassword(.zhihuishu) } catch {
            LearningLoginRetry.log("zhihuishu", "storageFailed", error: error)
            storageFailure = true
        }
    }

    private func invalidateSession(explicit: Bool = false) {
        stopRefresh()
        discardSession(explicit: explicit)
        needsLogin = true
    }

    private func discardSession(explicit: Bool) {
        snapshotPending = false
        if explicit || !sync.enabled || (try? store.matches(savedSnapshot)) == true {
            if !store.deleteSnapshot() { storageFailure = true }
        }
        savedSnapshot = nil
        if let client { Task { await client.logout() } }
        client = nil
    }

    func close(preservingConsent: Bool = false, preservingSnapshot: Bool = false) {
        LearningLoginRetry.log("zhihuishu", preservingConsent ? "closeKeepingConsent" : "closeRevokingConsent")
        closed = true
        passwordProvider = nil
        if preservingSnapshot || sync.enabled {
            if !preservingConsent { revokeAutomaticLogin() }
            if !preservingSnapshot { clearTasks() }
            stopRefresh()
            if let client { Task { await client.logout() } }
            client = nil
        } else if preservingConsent {
            clearTasks()
            invalidateSession()
        } else {
            signOut()
        }
    }
}

struct ZhihuishuStore {
    let studentID: String
    private var identity: Data { Data("zhihuishu.tasks.\(studentID)".utf8) }
    private var hash: String { SHA256.hash(data: identity).map { String(format: "%02x", $0) }.joined() }
    private var consentKey: String { "zhihuishu.savedPasswordConsent.v1." + hash }
    var allowsAutomaticLogin: Bool {
        get { UserDefaults.standard.bool(forKey: consentKey) }
        nonmutating set {
            if newValue { UserDefaults.standard.set(true, forKey: consentKey) }
            else { UserDefaults.standard.removeObject(forKey: consentKey) }
        }
    }

    private var file: URL {
        return URL.cachesDirectory.appending(path: "zhihuishu-\(hash)")
    }

    private var sessions: LearningSessionStore<ZhihuishuSessionSnapshot> {
        LearningSessionStore(service: "zhihuishu", studentID: studentID)
    }

    func snapshot() throws -> ZhihuishuSessionSnapshot? { try sessions.snapshot() }
    func save(_ snapshot: ZhihuishuSessionSnapshot) throws { try sessions.save(snapshot) }
    func deleteSnapshot() -> Bool { sessions.deleteSnapshot() }

    func matches(_ previous: ZhihuishuSessionSnapshot?) throws -> Bool {
        guard let previous, let current = try snapshot() else { return false }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(previous) == encoder.encode(current)
    }

    func cache(_ rows: [ZhihuishuCourseTask], missing: [ZhihuishuCourseTasks.MissingList]) throws {
        guard missing.isEmpty else { return }
        let data = try AccountDataVault.seal(JSONEncoder().encode(rows), authenticating: identity)
        try data.write(to: file, options: .atomic)
    }

    var taskDate: Date? {
        (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    func cachedTasks() throws -> [ZhihuishuCourseTask] {
        let data = try AccountDataVault.open(Data(contentsOf: file), authenticating: identity)
        return try JSONDecoder().decode([ZhihuishuCourseTask].self, from: data)
    }

    func clearTasks() -> Bool {
        if FileManager.default.fileExists(atPath: file.path) {
            do { try FileManager.default.removeItem(at: file) } catch { return false }
        }
        return true
    }
}
