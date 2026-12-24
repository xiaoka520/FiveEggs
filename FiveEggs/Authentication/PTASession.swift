import Foundation
import Observation
import WUSTFoundation

@MainActor @Observable
final class PTASession {
    private let store: PTASessionStore
    private let cache: PTATaskCache
    private var snapshot: PTASessionSnapshot?
    private var client: PTAClient?
    private(set) var entry: PTATaskCache.Entry?
    private(set) var failure: String?
    private(set) var expired = false
    @ObservationIgnored private var closed = false
    private var request: Task<Void, Never>?
    private let renew: @MainActor (String, String) async throws -> PTAClient

    var connected: Bool { snapshot != nil && !expired }
    var loading: Bool { request != nil }

    init(studentID: String, renew: @escaping @MainActor (String, String) async throws -> PTAClient = {
        try await PTAClient.login(account: $0, password: $1, automaticallyVerifyCaptcha: true)
    }) {
        store = PTASessionStore(studentID: studentID)
        cache = PTATaskCache(studentID: studentID)
        self.renew = renew
    }

    @discardableResult
    func reloadIfChanged() -> Bool {
        guard !closed else { return false }
        do {
            guard try !store.matches(snapshot) else { return false }
            LearningLoginRetry.log("pta", "snapshotChanged")
            let incoming = try store.read()
            if !store.sync.syncsRenewal, let incoming, let saved = try store.sync.renewalLogin(.pta), saved.account != incoming.account {
                try store.sync.setRenewalLogin(.pta, account: "", password: nil)
            }
            reset()
            snapshot = incoming
            if let incoming {
                entry = try? cache.read(session: incoming)
                start(restoreOnly: true)
            } else {
                try? cache.clear()
                resumeLogin()
            }
        } catch {
            LearningLoginRetry.log("pta", "storageFailed", error: error)
            failure = error.localizedDescription
        }
        return true
    }

    func resumeLogin() {
        guard !closed, !reloadIfChanged(), !loading, !expired, client == nil else { return }
        do {
            if try snapshot != nil || store.sync.renewalLogin(.pta) != nil { start(restoreOnly: true) }
            else { LearningLoginRetry.log("pta", "noSavedLogin") }
        } catch {
            LearningLoginRetry.log("pta", "storageFailed", error: error)
            failure = error.localizedDescription
        }
    }

    func signIn(_ candidate: PTAClient, renewalPassword: String?) throws {
        LearningLoginRetry.log("pta", renewalPassword == nil ? "manualWithoutRenewal" : "manualWithRenewal")
        guard !closed else { throw CancellationError() }
        let value = candidate.sessionSnapshot()
        let previous = try store.sync.renewalLogin(.pta)
        try store.sync.setRenewalLogin(.pta, account: candidate.account ?? "", password: renewalPassword)
        do { try store.save(value) }
        catch {
            try store.sync.setRenewalLogin(.pta, account: previous?.account ?? "", password: previous?.password)
            throw error
        }
        reset()
        try? cache.clear()
        client = candidate
        snapshot = value
        if !ProcessInfo.processInfo.isLowPowerModeEnabled { start(restoreOnly: false) }
    }

    func refresh(force: Bool = false, preload: Bool = false) async {
        await request?.value
        if preload && (failure != nil || ProcessInfo.processInfo.isLowPowerModeEnabled) { return }
        guard !Task.isCancelled, connected, force || !LearningPreloader.isFresh(entry?.fetchedAt) else { return }
        start(restoreOnly: false)
        await request?.value
    }

    private func start(restoreOnly: Bool) {
        guard !closed, !loading else { return }
        failure = nil
        request = Task {
            defer { if !Task.isCancelled { request = nil } }
            do {
                try Task.checkCancellation()
                LearningLoginRetry.log("pta", restoreOnly ? "restore" : "refresh")
                var tasks: [PTATask]?
                do {
                    if client == nil, let snapshot {
                        LearningLoginRetry.log("pta", "snapshotRestoreStarted")
                        let restored = try await PTAClient.restoreSession(snapshot)
                        try Task.checkCancellation()
                        guard !reloadIfChanged() else { return }
                        client = restored
                        LearningLoginRetry.log("pta", restored == nil ? "snapshotExpired" : "snapshotRestored")
                    }
                    guard let client else { throw PTAError.loginRequired }
                    if !restoreOnly { tasks = try await client.fetchCourseTasks() }
                } catch PTAError.loginRequired {
                    try Task.checkCancellation()
                    guard !reloadIfChanged() else { return }
                    client = nil
                    guard let saved = try store.sync.renewalLogin(.pta),
                          snapshot == nil || saved.account == snapshot?.account else {
                        LearningLoginRetry.log("pta", "credentialMissingOrMismatched")
                        throw PTAError.loginRequired
                    }
                    LearningLoginRetry.log("pta", "renewalStarted")
                    let renewed = try await renew(saved.account, saved.password)
                    try Task.checkCancellation()
                    guard !reloadIfChanged(), renewed.account == saved.account,
                          try store.sync.renewalLogin(.pta) == saved else { return }
                    client = renewed
                    LearningLoginRetry.log("pta", "renewed")
                    if !restoreOnly { tasks = try await renewed.fetchCourseTasks() }
                }
                try Task.checkCancellation()
                guard let client, !reloadIfChanged() else { return }
                let updated = client.sessionSnapshot()
                let previous = snapshot
                try store.save(updated)
                snapshot = updated
                LearningLoginRetry.log("pta", restoreOnly ? "connected" : "tasksFetched")
                if let tasks {
                    let now = Date()
                    entry = try cache.write(tasks, at: now, account: updated.account ?? "", session: updated)
                } else if entry != nil {
                    try cache.renew(from: previous, to: updated, account: updated.account ?? "")
                }
            } catch PTAError.captchaRequired {
                LearningLoginRetry.log("pta", "captchaRequired")
                guard !Task.isCancelled, !reloadIfChanged() else { return }
                client = nil
                expired = true
                failure = String(localized: "PTA 自动验证未完成，自动续登已暂停。")
            } catch PTAError.mfaRequired {
                LearningLoginRetry.log("pta", "mfaRequired")
                guard !Task.isCancelled, !reloadIfChanged() else { return }
                client = nil
                expired = true
                failure = String(localized: "PTA 要求多因素身份验证，自动续登已暂停。")
            } catch PTAError.loginRequired, PTAError.loginRejected {
                LearningLoginRetry.log("pta", "loginRequiredOrRejected")
                guard !Task.isCancelled, !reloadIfChanged() else { return }
                client = nil
                expired = true
                failure = String(localized: "请重新登录 PTA。")
            } catch {
                LearningLoginRetry.log("pta", "failed", error: error)
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    func clearTasks() {
        request?.cancel()
        request = nil
        entry = nil
        do { try cache.clear() }
        catch {
            LearningLoginRetry.log("pta", "storageFailed", error: error)
            failure = error.localizedDescription
        }
    }

    private func reset() {
        request?.cancel()
        request = nil
        client = nil
        snapshot = nil
        entry = nil
        failure = nil
        expired = false
    }

    func signOut() {
        LearningLoginRetry.log("pta", "signOut")
        guard !reloadIfChanged() else { return }
        reset()
        clearTasks()
        do {
            try store.sync.setRenewalLogin(.pta, account: "", password: nil)
            try store.remove()
        } catch {
            LearningLoginRetry.log("pta", "storageFailed", error: error)
            failure = error.localizedDescription
        }
    }

    func close() {
        closed = true
        reset()
    }
}
