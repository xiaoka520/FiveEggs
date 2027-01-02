import Foundation
import Observation
import WUSTFoundation

/// The campus ID scopes local storage only. It is never sent to WE Learn.
@MainActor @Observable
final class WeLearnSession {
    private(set) var client: WeLearnClient?
    private(set) var tasks: [WeLearnTaskRow]?
    private(set) var loading = false
    private(set) var failed = false
    private(set) var loginFailure: String?
    @ObservationIgnored let loginRetry = LearningLoginRetry(platform: "welearn")
    private(set) var expired = false
    private(set) var needsLogin = false
    private(set) var storageFailure = false
    @ObservationIgnored private var tasksRequested = false
    @ObservationIgnored private var request: Task<Void, Never>?
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var savedSnapshot: WeLearnSessionSnapshot?
    @ObservationIgnored private var fetchedAt: Date?
    @ObservationIgnored private let taskCache: WeLearnTaskCache
    @ObservationIgnored private let store: LearningSessionStore<WeLearnSessionSnapshot>

    private let passwordLogin: @MainActor (WeLearnClient, String) async throws -> WeLearnLoginStep

    init(studentID: String, passwordLogin: @escaping @MainActor (WeLearnClient, String) async throws -> WeLearnLoginStep = {
        try await $0.login(password: $1)
    }) {
        self.passwordLogin = passwordLogin
        taskCache = WeLearnTaskCache(studentID: studentID)
        store = LearningSessionStore(service: "welearn", studentID: studentID)
    }

    var savedCredential: LearningSync.Credential? {
        if store.sync.syncsRenewal { return try? store.sync.renewalLogin(.welearn) }
        return try? store.sync.credential(.welearn) ?? store.sync.renewalLogin(.welearn)
    }

    func signIn(_ candidate: WeLearnClient, password: String? = nil, automaticLogin: Bool = true) {
        guard !closed, !loading, client == nil else { return }
        LearningLoginRetry.log("welearn", automaticLogin ? "manualWithRenewal" : "manualWithoutRenewal")
        storageFailure = false
        store.sync.allowsWeLearnRenewal = automaticLogin
        do {
            try store.sync.setRenewalLogin(.welearn, account: candidate.account, password: automaticLogin ? password : nil)
            if !store.sync.syncsRenewal {
                if let password, automaticLogin {
                    try store.sync.save(.welearn, account: candidate.account, password: password)
                } else {
                    try store.sync.deletePassword(.welearn)
                }
            }
        } catch {
            LearningLoginRetry.log("welearn", "storageFailed", error: error)
            storageFailure = true
        }
        prepareAccount(candidate.account)
        needsLogin = false
        expired = false
        client = candidate
        if ProcessInfo.processInfo.isLowPowerModeEnabled { start(allowSavedLogin: false) }
        else { refresh() }
    }

    func reloadSyncedLogin() {
        guard store.sync.enabled, !loading, !closed else { return }
        do {
            let incoming = try store.snapshot()
            if let savedSnapshot, incoming != savedSnapshot {
                client = nil
                self.savedSnapshot = nil
                discardTasks()
            }
            if client == nil, incoming != nil || (!expired && savedCredential != nil) {
                needsLogin = false
                prepareLogin()
            }
        } catch { storageFailure = true }
    }

    func prepareLogin() {
        guard !closed, !loading, client == nil, !needsLogin else { return }
        start(allowSavedLogin: true)
    }

    func waitForPreload() async { await request?.value }

    func preload() async {
        await request?.value
        guard !closed, !Task.isCancelled, !ProcessInfo.processInfo.isLowPowerModeEnabled,
              client != nil, !needsLogin, !failed else { return }
        refreshOnAppear()
        await request?.value
    }

    func refreshOnAppear() {
        guard !closed else { return }
        let snapshot = try? store.snapshot()
        if store.sync.enabled, let savedSnapshot, savedSnapshot != snapshot {
            discardTasks()
        }
        if tasks == nil, let entry = try? taskCache.read(session: snapshot) {
            tasks = entry.rows
            fetchedAt = entry.fetchedAt
        }
        if !failed, LearningPreloader.isFresh(fetchedAt), !needsLogin,
           !store.sync.enabled || snapshot == savedSnapshot { return }
        refresh()
    }

    func refresh() {
        guard !closed else { return }
        if loading { tasksRequested = true; return }
        if needsLogin {
            guard store.sync.enabled, (try? store.snapshot()) != nil else { return }
            needsLogin = false
        }
        tasksRequested = true
        start(allowSavedLogin: false)
    }

    private func start(allowSavedLogin: Bool) {
        loginRetry.cancel()
        loginFailure = nil
        let restoring = client == nil
        if restoring { LearningLoginRetry.log("welearn", "restore") }
        else { LearningLoginRetry.log("welearn", "refresh") }
        loading = true
        failed = false
        request = Task { [self] in
            defer {
                if !Task.isCancelled { loading = false; request = nil; tasksRequested = false }
            }
            defer {
                if restoring, !Task.isCancelled {
                    if client != nil { LearningLoginRetry.log("welearn", "connected") }
                    else if !failed { LearningLoginRetry.log("welearn", "manualLoginRequired") }
                }
            }
            do {
                var missingSessionOwner: String?
                if store.sync.enabled, let previous = savedSnapshot, try store.snapshot() != previous {
                    // Keep the previous owner (including Apple's empty name) if the
                    // synced snapshot disappeared without a replacement.
                    missingSessionOwner = client?.account
                    client = nil
                    discardTasks()
                    savedSnapshot = nil
                }
                if client == nil, let snapshot = try store.snapshot() {
                    savedSnapshot = snapshot
                    LearningLoginRetry.log("welearn", "snapshotRestoreStarted")
                    let restored = try await WeLearnClient.restoreSession(snapshot)
                    try Task.checkCancellation()
                    LearningLoginRetry.log("welearn", restored != nil ? "snapshotRestored" : "snapshotExpired")
                    client = restored
                }
                let neededPassword = client == nil
                if neededPassword, allowSavedLogin || savedSnapshot != nil || missingSessionOwner != nil {
                    client = try await loginWithSavedPassword(account: savedSnapshot == nil ? missingSessionOwner : nil)
                }
                guard let client else {
                    if savedSnapshot != nil { throw WeLearnLoginError.sessionNotConfirmed }
                    needsLogin = true
                    return
                }
                // Save before fetching tasks so a failed query cannot lose a new login.
                try await persist(client)
                guard self.client != nil, tasksRequested else { return }
                // WF filters by completion status and sorts by deadline, undated last.
                #if DEBUG
                StartupTraffic.mark("WeLearnTasks")
                #endif
                let rows: [WeLearnPendingTask]
                do {
                    rows = try await WUSTOperation.weLearnTasks.perform { try await client.fetchCourseTasks() }
                } catch let failure as WUSTFailure where failure.code == .expired {
                    LearningLoginRetry.log("welearn", "sessionExpired")
                    // WF has already tried SSO. Retry only the same independent account.
                    guard !neededPassword, !client.account.isEmpty,
                          let renewed = try await loginWithSavedPassword(account: client.account) else {
                        throw WeLearnLoginError.sessionNotConfirmed
                    }
                    self.client = renewed
                    try await persist(renewed)
                    guard self.client != nil else { return }
                    rows = try await WUSTOperation.weLearnTasks.perform { try await renewed.fetchCourseTasks() }
                }
                try Task.checkCancellation()
                LearningLoginRetry.log("welearn", "tasksFetched")
                guard let current = self.client else { return }
                let confirmed = try await LearningPreloader.confirmTasks(
                    rows, populated: tasks?.isEmpty == false, completeEmpty: { $0.isEmpty }
                ) {
                    guard !closed, self.client === current else { throw CancellationError() }
                    return try await current.fetchCourseTasks()
                }
                guard !closed, self.client === current else { return }
                try await persist(current)
                try Task.checkCancellation()
                guard self.client != nil else { return }
                let date = Date.now
                let display = confirmed.map(WeLearnTaskRow.init)
                tasks = display
                fetchedAt = date
                do {
                    try await LearningRequest.write { [taskCache, savedSnapshot, account = current.account] in
                        _ = try taskCache.write(display, at: date, account: account, session: savedSnapshot)
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    LearningLoginRetry.log("welearn", "storageFailed", error: error)
                    storageFailure = true
                }
            } catch {
                guard !Task.isCancelled, !campusReadCancelled(error) else { return }
                LearningLoginRetry.log("welearn", "requestFailed", error: error)
                if restoring, client == nil {
                    LearningLoginRetry.log("welearn", "failed", error: error)
                    loginFailure = campusErrorMessage(error)
                    loginRetry.failed(error) { [weak self] in
                        guard let self, !self.closed, !self.loading, !self.needsLogin, self.client == nil else { return }
                        self.tasksRequested = !ProcessInfo.processInfo.isLowPowerModeEnabled
                        self.start(allowSavedLogin: true)
                    }
                }
                if WUSTOperation.weLearnTasks.failure(for: error).code == .expired {
                    signOut(explicit: false)
                    expired = true
                } else {
                    // A successful SSO renewal may be followed by a failed task retry.
                    if let client { try? await persist(client) }
                    guard !Task.isCancelled else { return }
                    failed = true
                }
            }
        }
    }

    private func loginWithSavedPassword(account: String? = nil) async throws -> WeLearnClient? {
        try Task.checkCancellation()
        guard store.sync.allowsWeLearnRenewal else { LearningLoginRetry.log("welearn", "renewalDisabled"); return nil }
        guard let saved = savedCredential else { LearningLoginRetry.log("welearn", "passwordUnavailable"); return nil }
        guard account == nil || saved.account == account,
              try store.snapshot() == savedSnapshot else { return nil }
        if let savedSnapshot {
            // The SDK snapshot exposes the login name only through Codable.
            struct Owner: Decodable { let account: String }
            let owner = try JSONDecoder().decode(Owner.self, from: JSONEncoder().encode(savedSnapshot))
            guard owner.account == saved.account else { LearningLoginRetry.log("welearn", "ownerMismatch"); return nil }
        }
        let candidate = try WeLearnClient(account: saved.account)
        do {
            LearningLoginRetry.log("welearn", "passwordLoginStarted")
            let step = try await passwordLogin(candidate, saved.password)
            try Task.checkCancellation()
            guard step == .authenticated, store.sync.allowsWeLearnRenewal, savedCredential == saved,
                  try store.snapshot() == savedSnapshot else { return nil }
            prepareAccount(candidate.account)
            return candidate
        } catch where WUSTOperation.weLearnLogin.failure(for: error).code == .denied {
            LearningLoginRetry.log("welearn", "rejected")
            return nil
        }
    }

    private func persist(_ client: WeLearnClient) async throws {
        do {
            let snapshot = try await client.sessionSnapshot()
            try Task.checkCancellation()
            if store.sync.enabled, let previous = savedSnapshot, try store.snapshot() != previous {
                // A different device replaced or removed this account during the fetch.
                self.client = nil
                discardTasks()
                savedSnapshot = nil
                needsLogin = true
                return
            }
            if snapshot != savedSnapshot {
                try store.save(snapshot)
                let previous = savedSnapshot
                savedSnapshot = snapshot
                try await LearningRequest.write { [taskCache, account = client.account] in
                    try taskCache.renew(from: previous, to: snapshot, account: account)
                }
                try Task.checkCancellation()
            }
        } catch where WUSTOperation.weLearnLogin.failure(for: error).code == .staleStep {
            // No confirmed replacement yet. Keep the existing Keychain snapshot.
            throw WeLearnLoginError.invalidStep
        } catch {
            try Task.checkCancellation()
            storageFailure = true
        }
    }

    private func prepareAccount(_ account: String) {
        guard !account.isEmpty, let entry = try? taskCache.read(session: savedSnapshot),
              entry.account == account else {
            discardTasks()
            return
        }
        tasks = entry.rows
        fetchedAt = entry.fetchedAt
    }

    private func discardTasks() {
        tasks = nil
        fetchedAt = nil
        do { try LearningRequest.clear { try taskCache.clear() } } catch {
            LearningLoginRetry.log("welearn", "storageFailed", error: error)
            storageFailure = true
        }
    }

    func clearTasks() {
        stopRequest()
        discardTasks()
    }

    private func stopRequest() {
        loginRetry.cancel()
        loginFailure = nil
        tasksRequested = false
        request?.cancel()
        request = nil
        loading = false
        failed = false
    }

    func signOut(explicit: Bool = true) {
        LearningLoginRetry.log("welearn", explicit ? "signOut" : "sessionExpired")
        needsLogin = true
        if explicit || !store.sync.enabled || (savedSnapshot != nil && (try? store.snapshot()) == savedSnapshot) {
            storageFailure = !store.deleteSnapshot()
        }
        savedSnapshot = nil
        if explicit {
            store.sync.allowsWeLearnRenewal = true
            do {
                try store.sync.setRenewalLogin(.welearn, account: "", password: nil)
                if !store.sync.syncsRenewal { try store.sync.deletePassword(.welearn) }
            } catch {
                LearningLoginRetry.log("welearn", "storageFailed", error: error)
                storageFailure = true
            }
        }
        let old = client
        client = nil
        let outstanding = request
        stopRequest()
        if explicit { discardTasks() }
        if let old {
            Task {
                await outstanding?.value
                try? await old.clearSession()
            }
        }
    }

    // Closing the campus session is not a WE Learn logout.
    func close() {
        closed = true
        savedSnapshot = nil
        stopRequest()
        client = nil
    }
}
