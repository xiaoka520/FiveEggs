import CryptoKit
import Foundation
import Observation
import WUSTFoundation

/// Sessions can sync through Keychain. Course results stay local.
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
    private var client: ZhihuishuSchoolSession?
    var isSignedIn: Bool { client != nil && !needsLogin }
    // Opening the page during login upgrades that same request to include tasks.
    @ObservationIgnored private var fetchedAt: Date?
    @ObservationIgnored private var tasksRequested = false
    @ObservationIgnored private var request: Task<Void, Never>?
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var savedSnapshot: ZhihuishuSessionSnapshot?
    @ObservationIgnored private var snapshotPending = false
    @ObservationIgnored private var schoolLogin: (@MainActor () async throws -> ZhihuishuSchoolSession?)?
    @ObservationIgnored private let store: ZhihuishuStore

    init(studentID: String) {
        self.studentID = studentID
        store = ZhihuishuStore(studentID: studentID)
    }

    var allowsAutomaticLogin: Bool { store.allowsAutomaticLogin }

    var sync: LearningSync { LearningSync(studentID: studentID) }

    func prepareLogin(using login: @escaping @MainActor () async throws -> ZhihuishuSchoolSession?) {
        guard !closed else { return }
        schoolLogin = login
        guard !loading, client == nil else { return }
        start()
    }

    func reloadSyncedLogin() {
        guard sync.enabled, !closed, !loading else { return }
        do {
            if try store.access.isRevoked() {
                if client != nil || savedSnapshot != nil { resetAfterRevocation() }
                return
            }
            if let savedSnapshot, try !store.matches(savedSnapshot) {
                client = nil
                self.savedSnapshot = nil
                clearTasks()
            }
            if client == nil { start() }
        } catch {
            LearningLoginRetry.log("zhihuishu", "storageReadFailed", error: error)
            start()
        }
    }

    // The remote device owns the Keychain change. Discard only this process's state.
    private func resetAfterRevocation() {
        client = nil
        savedSnapshot = nil
        snapshotPending = false
        needsLogin = true
        clearTasks()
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
        do { try store.access.setPermission(true) }
        catch { storageFailure = true; return }
        LearningLoginRetry.log("zhihuishu", "consentGranted")
        if !loading, client == nil { needsLogin = true }
    }

    func connect() {
        grantAutomaticLogin()
        guard !closed, !loading, client == nil else { return }
        needsLogin = false
        tasksRequested = !ProcessInfo.processInfo.isLowPowerModeEnabled
        start()
    }

    func refresh() {
        guard !closed else { return }
        restoreTasks()
        tasksRequested = true
        if !loading { start() }
    }

    private func automaticLogin() async throws -> ZhihuishuSchoolSession? {
        try Task.checkCancellation()
        guard try await loginRetry.readWithRetry({ try store.access.permission() }) == true else {
            LearningLoginRetry.log("zhihuishu", "consentMissing")
            return nil
        }
        let candidate: ZhihuishuSchoolSession
        do {
            guard let result = try await schoolLogin?() else { return nil }
            guard result.studentID == studentID else {
                await result.logout()
                throw ZhihuishuLoginError.additionalVerificationRequired
            }
            candidate = result
        } catch let error as URLError {
            throw error
        } catch {
            try Task.checkCancellation()
            LearningLoginRetry.log("zhihuishu", "automaticLoginFailed", error: error)
            loginFailure = campusErrorMessage(error)
            return nil
        }
        try Task.checkCancellation()
        guard try await loginRetry.readWithRetry({ try store.access.permission() }) == true else { return nil }
        return candidate
    }

    private func saveSession(_ candidate: ZhihuishuSchoolSession, renewing: Bool) async throws {
        let snapshot = try await candidate.sessionSnapshot()
        try Task.checkCancellation()
        if try await loginRetry.readWithRetry({ try store.access.isRevoked() }) {
            resetAfterRevocation()
            return
        }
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
                try store.access.migrateLegacyConsent()
                if sync.enabled, let savedSnapshot,
                   try await loginRetry.readWithRetry({ try store.matches(savedSnapshot) }) == false {
                    client = nil
                    self.savedSnapshot = nil
                }
                // Re-read both items together: a session may arrive before its cloud grant.
                let state = try await loginRetry.readWithRetry(
                    pending: { $0.permission == nil && $0.snapshot == nil && client == nil }
                ) { () -> (permission: Bool?, snapshot: ZhihuishuSessionSnapshot?) in
                    let permission = try store.access.permission()
                    if sync.syncsRenewal && permission == false { return (false, nil) }
                    return (permission, client == nil ? try store.snapshot() : nil)
                }
                if sync.syncsRenewal, state.permission == false {
                    resetAfterRevocation()
                    return
                }
                if let snapshot = state.snapshot, snapshot.studentID == studentID {
                    savedSnapshot = snapshot
                    LearningLoginRetry.log("zhihuishu", "snapshotRestoreStarted")
                    let restored = try await WUSTLoginClient.restoreZhihuishuSession(snapshot, studentID: studentID)
                    try Task.checkCancellation()
                    if try await loginRetry.readWithRetry({ try store.access.isRevoked() }) {
                        resetAfterRevocation()
                        return
                    }
                    LearningLoginRetry.log("zhihuishu", restored != nil ? "snapshotRestored" : "snapshotExpired")
                    if let restored { client = restored }
                    else { discardSession(explicit: false) }
                }
                let needsSSO = client == nil
                if needsSSO {
                    client = try await automaticLogin()
                    snapshotPending = client != nil
                }
                guard let client else { needsLogin = true; return }
                needsLogin = false
                let newLogin = snapshotPending
                if snapshotPending { try await saveSession(client, renewing: needsSSO) }
                guard self.client != nil, tasksRequested else { return }
                let result: ZhihuishuCourseTasks
                do {
                    result = try await client.fetchCourseTasks()
                } catch ZhihuishuLoginError.additionalVerificationRequired {
                    LearningLoginRetry.log("zhihuishu", "verificationRequired")
                    try Task.checkCancellation()
                    // A fresh login asking for verification needs the user. Do not loop.
                    guard !newLogin, !needsSSO,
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
        do {
            try store.access.setPermission(false)
            try sync.removeLegacyZhihuishuLocalPassword()
        } catch {
            LearningLoginRetry.log("zhihuishu", "storageFailed", error: error)
            storageFailure = true
        }
    }

    func signOut() {
        LearningLoginRetry.log("zhihuishu", "signOut")
        clearTasks()
        revokeAutomaticLogin()
        invalidateSession(explicit: true)
        do { try sync.removeLegacyZhihuishuCloudPasswordIfEnabled() } catch {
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
        schoolLogin = nil
        if preservingSnapshot || sync.enabled {
            if !preservingConsent && !sync.syncsRenewal { revokeAutomaticLogin() }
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
    fileprivate var access: SchoolLearningAccess {
        SchoolLearningAccess(platform: .zhihuishu, studentID: studentID)
    }
    var allowsAutomaticLogin: Bool {
        get { access.allowsAutomaticLogin }
        nonmutating set { access.allowsAutomaticLogin = newValue }
    }

    private var file: URL {
        return URL.cachesDirectory.appending(path: "zhihuishu-\(hash)")
    }

    private var sessions: LearningSessionStore<ZhihuishuSessionSnapshot> {
        access.sessions()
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
