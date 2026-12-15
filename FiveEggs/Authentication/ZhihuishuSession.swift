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
    private(set) var storageFailure = false
    @ObservationIgnored private var client: ZhihuishuClient?
    @ObservationIgnored private var request: Task<Void, Never>?
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var savedSnapshot: ZhihuishuSessionSnapshot?
    @ObservationIgnored private var snapshotPending = false
    @ObservationIgnored private let store: ZhihuishuStore

    init(studentID: String) {
        self.studentID = studentID
        store = ZhihuishuStore(studentID: studentID)
    }

    var allowsAutomaticLogin: Bool { store.allowsAutomaticLogin }

    var sync: LearningSync { LearningSync(studentID: studentID) }

    func refreshOnAppear() {
        if needsLogin, sync.enabled, (try? store.snapshot()) != nil { needsLogin = false }
        if !needsLogin { refresh() }
    }

    func grantAutomaticLogin() {
        guard !closed, needsLogin else { return }
        store.allowsAutomaticLogin = true
    }

    #if os(iOS) || os(macOS)
    func signInWithConsent(password: String) async throws {
        guard allowsAutomaticLogin, needsLogin, !closed, !loading else { return }
        let candidate = try ZhihuishuClient(studentID: studentID)
        try await candidate.loginAutomatically(password: password, hasAcceptedTerms: true)
        try Task.checkCancellation()
        guard !closed, allowsAutomaticLogin, needsLogin, !loading else { await candidate.logout(); return }
        signedIn(candidate)
    }
    #endif

    func signedIn(_ candidate: ZhihuishuClient, password: String? = nil) {
        guard !closed, candidate.studentID == studentID, !loading else {
            Task { await candidate.logout() }
            return
        }
        client = candidate
        snapshotPending = true
        needsLogin = false
        refresh()
        if let password {
            do { try sync.save(.zhihuishu, account: studentID, password: password) }
            catch { storageFailure = true }
        }
    }

    func refresh() {
        guard !closed, !loading else { return }
        if tasks == nil { tasks = try? store.cachedTasks() }
        loading = true
        failed = false
        failureDetail = nil
        storageFailure = false
        request = Task {
            defer { if !Task.isCancelled { loading = false; request = nil } }
            do {
                if sync.enabled, let savedSnapshot, try !store.matches(savedSnapshot) {
                    client = nil
                    self.savedSnapshot = nil
                }
                if client == nil {
                    guard let snapshot = try store.snapshot(), snapshot.studentID == studentID else {
                        needsLogin = true
                        return
                    }
                    savedSnapshot = snapshot
                    let candidate = try ZhihuishuClient(studentID: studentID)
                    let restored = try await candidate.restoreSession(snapshot)
                    try Task.checkCancellation()
                    guard restored else { invalidateSession(); return }
                    client = candidate
                }
                guard let client else { return }
                // Persist a verified login even if the course directory subsequently fails.
                if snapshotPending {
                    do {
                        let snapshot = try await client.sessionSnapshot()
                        try Task.checkCancellation()
                        try store.save(snapshot)
                        savedSnapshot = snapshot
                        snapshotPending = false
                    } catch ZhihuishuLoginError.additionalVerificationRequired {
                        throw ZhihuishuLoginError.additionalVerificationRequired
                    } catch {
                        try Task.checkCancellation()
                        storageFailure = true
                    }
                }
                var result = try await client.fetchCourseTasks()
                try Task.checkCancellation()
                if result.missingLists.contains(.directory(.shared)) || result.missingLists.contains(.directory(.flipped)) {
                    // The reader exposes both directories together. Keep the first response if retry regresses.
                    tasks = result.exams + result.assignments
                    issues = result.issues
                    do {
                        let retry = try await client.fetchCourseTasks()
                        if retry.missingLists.count < result.missingLists.count,
                           retry.missingLists.allSatisfy(result.missingLists.contains) {
                            result = retry
                        }
                    } catch ZhihuishuLoginError.additionalVerificationRequired {
                        throw ZhihuishuLoginError.additionalVerificationRequired
                    } catch {
                        // Retain the partial result and its warning.
                    }
                    try Task.checkCancellation()
                }
                let rows = result.exams + result.assignments
                tasks = rows
                issues = result.issues
                do { try store.cache(rows, missing: result.missingLists) }
                catch { storageFailure = true }
            } catch {
                guard !Task.isCancelled else { return }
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
        request?.cancel()
        request = nil
        loading = false
        failed = false
        failureDetail = nil
    }

    func clearTasks() {
        stopRefresh()
        tasks = nil
        issues = []
        storageFailure = !store.clearTasks()
    }

    func signOut() {
        store.allowsAutomaticLogin = false
        clearTasks()
        invalidateSession(explicit: true)
        do { try sync.deletePassword(.zhihuishu) } catch { storageFailure = true }
    }

    private func invalidateSession(explicit: Bool = false) {
        stopRefresh()
        snapshotPending = false
        if explicit || !sync.enabled || (try? store.matches(savedSnapshot)) == true {
            if !store.deleteSnapshot() { storageFailure = true }
        }
        savedSnapshot = nil
        if let client { Task { await client.logout() } }
        client = nil
        needsLogin = true
    }

    func close(preservingConsent: Bool = false, preservingSnapshot: Bool = false) {
        closed = true
        if preservingSnapshot || sync.enabled {
            if !preservingConsent { store.allowsAutomaticLogin = false }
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
