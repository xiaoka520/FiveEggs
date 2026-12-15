import Foundation
import Observation
import WUSTFoundation

/// The campus ID scopes local storage only. It is never sent to WE Learn.
@MainActor @Observable
final class WeLearnSession {
    private(set) var client: WeLearnClient?
    private(set) var tasks: [WeLearnPendingTask]?
    private(set) var loading = false
    private(set) var failed = false
    private(set) var expired = false
    private(set) var needsLogin = false
    private(set) var storageFailure = false
    @ObservationIgnored private var request: Task<Void, Never>?
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var savedSnapshot: WeLearnSessionSnapshot?
    @ObservationIgnored private let store: LearningSessionStore<WeLearnSessionSnapshot>

    init(studentID: String) {
        store = LearningSessionStore(service: "welearn", studentID: studentID)
    }

    var syncedCredential: LearningSync.Credential? { try? store.sync.credential(.welearn) }

    func signIn(_ candidate: WeLearnClient, password: String? = nil) {
        guard !closed, !loading, client == nil else { return }
        storageFailure = false
        do {
            if let password {
                try store.sync.save(.welearn, account: candidate.account, password: password)
            } else if candidate.account.isEmpty {
                try store.sync.deletePassword(.welearn)
            }
        } catch { storageFailure = true }
        needsLogin = false
        expired = false
        client = candidate
        refresh()
    }

    func refresh() {
        guard !loading, !closed else { return }
        if needsLogin {
            guard store.sync.enabled, (try? store.snapshot()) != nil else { return }
            needsLogin = false
        }
        loading = true
        failed = false
        request = Task {
            defer {
                if !Task.isCancelled { loading = false; request = nil }
            }
            do {
                if store.sync.enabled, let previous = savedSnapshot, try store.snapshot() != previous {
                    client = nil
                    tasks = nil
                    savedSnapshot = nil
                }
                if client == nil {
                    guard let snapshot = try store.snapshot() else {
                        needsLogin = true
                        return
                    }
                    savedSnapshot = snapshot
                    let restored = try await WeLearnClient.restoreSession(snapshot)
                    try Task.checkCancellation()
                    guard let restored else { throw WeLearnLoginError.sessionNotConfirmed }
                    client = restored
                }
                guard let client else { return }
                // Save before fetching tasks so a failed query cannot lose a new login.
                try await persist(client)
                guard self.client != nil else { return }
                // WF filters by completion status and sorts by deadline, undated last.
                let rows = try await client.pendingTasks()
                try Task.checkCancellation()
                tasks = rows
                try await persist(client)
            } catch {
                guard !Task.isCancelled else { return }
                if error as? WeLearnLoginError == .sessionNotConfirmed {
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

    private func persist(_ client: WeLearnClient) async throws {
        do {
            let snapshot = try await client.sessionSnapshot()
            try Task.checkCancellation()
            if store.sync.enabled, let previous = savedSnapshot, try store.snapshot() != previous {
                // A different device replaced or removed this account during the fetch.
                self.client = nil
                tasks = nil
                savedSnapshot = nil
                needsLogin = true
                return
            }
            if snapshot != savedSnapshot {
                try store.save(snapshot)
                savedSnapshot = snapshot
            }
        } catch WeLearnLoginError.invalidStep {
            // No confirmed replacement yet. Keep the existing Keychain snapshot.
            throw WeLearnLoginError.invalidStep
        } catch {
            try Task.checkCancellation()
            storageFailure = true
        }
    }

    func clearTasks() {
        request?.cancel()
        request = nil
        tasks = nil
        loading = false
        failed = false
    }

    func signOut(explicit: Bool = true) {
        needsLogin = true
        if explicit || !store.sync.enabled || (savedSnapshot != nil && (try? store.snapshot()) == savedSnapshot) {
            storageFailure = !store.deleteSnapshot()
        }
        savedSnapshot = nil
        if explicit {
            do { try store.sync.deletePassword(.welearn) } catch { storageFailure = true }
        }
        let old = client
        client = nil
        let outstanding = request
        clearTasks()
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
        clearTasks()
        client = nil
    }
}
