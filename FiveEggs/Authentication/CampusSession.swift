import Foundation
import ImageIO
import OSLog
import Observation
import SwiftData
import WebKit
import WUSTFoundation

nonisolated enum CampusNetworkPreference {
    static let allowsIPv6Key = "campusAllowsIPv6"

    /// Credential preference after cached-session recovery. Only explicitly registered
    /// silent passkeys are eligible for background sign-in.
    enum SilentLogin: String, CaseIterable, Identifiable {
        /// Use the preferred available credential.
        case automatic
        /// Prefer an explicitly registered silent passkey.
        case passkey
        /// Prefer saved password and OTP.
        case otp
        var id: String { rawValue }
        /// Choices shown in Settings; the passkey entry only exists once a key is registered.
        static func options(hasPasskey: Bool) -> [SilentLogin] {
            allCases.filter { $0 != .passkey || hasPasskey }
        }
        var title: String {
            switch self {
            case .automatic: "自动"
            case .passkey: "通行密钥"
            case .otp: "OTP"
            }
        }
    }
    /// Whether the OTP secret syncs through iCloud Keychain (on by default). Off = device only.
    static let otpICloudSyncKey = "campusOTPICloudSync"
    static var otpICloudSync: Bool {
        UserDefaults.standard.object(forKey: otpICloudSyncKey) as? Bool ?? true
    }
    /// Store used by every login client. Switching the setting migrates the saved secret.
    nonisolated static func otpStore() -> KeychainOTPSecretStore {
        KeychainOTPSecretStore(synchronised: otpICloudSync)
    }
    static let silentLoginKey = "campusSilentLogin"
    static var silentLogin: SilentLogin {
        get { SilentLogin(rawValue: UserDefaults.standard.string(forKey: silentLoginKey) ?? "") ?? .automatic }
    }
}

/// Resolve the setting at the time of access so an existing login client cannot
/// move an OTP secret back to the previous keychain scope after a settings change.
nonisolated private struct CampusOTPSecretStore: OTPSecretStore {
    func load(account: String, host: String) throws -> OTPSecret? {
        try CampusNetworkPreference.otpStore().load(account: account, host: host)
    }

    func save(_ secret: OTPSecret, account: String, host: String) throws {
        try CampusNetworkPreference.otpStore().save(secret, account: account, host: host)
    }

    func delete(account: String, host: String) throws {
        try CampusNetworkPreference.otpStore().delete(account: account, host: host)
    }
}

nonisolated func makeCampusLoginClient(username: String) throws -> WUSTLoginClient {
    let allowsIPv6 = UserDefaults.standard.bool(forKey: CampusNetworkPreference.allowsIPv6Key)
    #if DEBUG
    let logger = Logger(subsystem: "top.listfx.FiveEggs", category: "Login")
    return try WUSTLoginClient(username: username, allowsIPv6: allowsIPv6, otpSecretStore: CampusOTPSecretStore(), sessionDiagnostics: { event in
        func scopes(_ entries: [LoginSessionDiagnostic.CookieScope]) -> String {
            entries.map { scope in
                "\(scope.domain)\(scope.path) (secure=\(scope.secure), expired=\(scope.expired), permitted=\(scope.domainPermittedForStudentInfo), applies=\(scope.appliesToStudentInfo))"
            }.joined(separator: ", ")
        }

        let fields = [
            "stage=\(event.stage.rawValue)",
            "status=\(event.statusCode.map(String.init) ?? "-")",
            "host=\(event.host ?? "-")",
            "path=\(event.path ?? "-")",
            "cookies=\(event.cookieCount)",
            "studentCookies=\(event.studentInfoCookieCount)",
            "hasStudentCookie=\(event.hasStudentInfoCookie)",
            "setCookieHeader=\(event.setCookieHeaderPresent)",
            "responseScopes=[\(scopes(event.responseCookieScopes))]",
            "storedScopes=[\(scopes(event.storedCookieScopes))]",
            "cookiePolicy=\(event.cookieAcceptPolicy ?? "-")",
            "storagePolicy=\(event.storageAcceptPolicy.map(String.init) ?? "-")",
            "shouldSetCookies=\(event.httpShouldSetCookies.map(String.init) ?? "-")",
            "redirectHost=\(event.redirectHost ?? "-")",
            "redirectPath=\(event.redirectPath ?? "-")",
            "scriptNavigation=\(event.containsScriptNavigation.map(String.init) ?? "-")",
            "scriptHost=\(event.scriptNavigationHost ?? "-")",
            "scriptPath=\(event.scriptNavigationPath ?? "-")"
        ]
        logger.debug("[WUSTSession] \(fields.joined(separator: " "), privacy: .public)")
    })
    #else
    return try WUSTLoginClient(username: username, allowsIPv6: allowsIPv6, otpSecretStore: CampusOTPSecretStore())
    #endif
}

nonisolated struct CampusCookie: Codable, Equatable, Sendable {
    let name: String
    let value: String
    let domain: String
    let path: String
    let expires: Date?
    let isHTTPOnly: Bool
    let sameSite: String?

    var isTeachingCookie: Bool { host == "bkjx.wust.edu.cn" }

    private var host: String {
        domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
    }

    init?(_ cookie: HTTPCookie) {
        name = cookie.name
        value = cookie.value
        domain = cookie.domain
        path = cookie.path
        expires = cookie.expiresDate
        isHTTPOnly = cookie.isHTTPOnly
        sameSite = cookie.sameSitePolicy?.rawValue
        guard isCampusCookie else { return nil }
    }

    private var isCampusCookie: Bool {
        ["bkjx.wust.edu.cn", "auth.wust.edu.cn", "wust.edu.cn"].contains(host)
    }

    func restore(at now: Date) -> HTTPCookie? {
        guard isCampusCookie, expires.map({ $0 > now }) ?? true else { return nil }
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: name, .value: value, .domain: domain, .path: path, .secure: "TRUE"
        ]
        if let expires { properties[.expires] = expires }
        if isHTTPOnly { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
        if let sameSite { properties[.sameSitePolicy] = sameSite }
        return HTTPCookie(properties: properties)
    }
}

struct CampusIdentityCode: Sendable {
    let image: CGImage
    let sceneName: String
    let fetchedAt: Date
    let expiresAt: Date
}

/// Thrown by `CampusSession.request` when a background session renewal needs a human to
/// finish the school's secondary verification. Not a password error: the client and its
/// challenge are kept alive in `CampusSession.pendingVerification` so the UI can continue
/// the same login.
struct SecondaryVerificationRequired: Error, Equatable {
    let isAutomaticOTPFailure: Bool
}

@MainActor
@Observable
final class CampusSession {
    @TaskLocal static var isManualRefresh = false
    private static let refreshInterval: TimeInterval = 50 * 60
    private static let maximumRenewalAttempts = 3

    private struct AuthenticatedSession {
        let client: WUSTLoginClient
        let renewedWithCredential: Bool
    }

    @ObservationIgnored let cache: CampusCache
    @ObservationIgnored private let studentID: String
    @ObservationIgnored private let context: ModelContext
    private var session: AuthenticatedSession?
    @ObservationIgnored private var cookies: [CampusCookie]
    @ObservationIgnored private var recovery: Task<AuthenticatedSession, Error>?
    /// A login whose password was accepted but the school demands a second factor. The client
    /// keeps its cookies and the challenge; `verificationWaiters` resume once it completes.
    private(set) var pendingVerification: SecondaryVerificationModel?
    private var requestedVerificationID: UUID?
    var requestedVerification: SecondaryVerificationModel? {
        guard let pendingVerification, pendingVerification.id == requestedVerificationID else { return nil }
        return pendingVerification
    }
    private struct VerificationWaiter {
        let id: UUID
        let continuation: CheckedContinuation<AuthenticatedSession, Error>
    }
    @ObservationIgnored private var verificationWaiters: [VerificationWaiter] = []
    @ObservationIgnored private var identityCodeRequest: Task<CampusIdentityCode, Error>?
    private var identityCode: CampusIdentityCode?
    private(set) var nickname: String?
    @ObservationIgnored private var nextRefreshAt = Date.now.addingTimeInterval(refreshInterval)
    @ObservationIgnored private var lastRecoveryError: Error?
    @ObservationIgnored private var closed = false

    init(studentID: String, context: ModelContext, client: WUSTLoginClient? = nil) {
        self.studentID = studentID
        cache = CampusCache(studentID: studentID)
        self.context = context
        nickname = try? WUSTAccount.cachedNickname(studentID: studentID, in: context)
        session = client.map { AuthenticatedSession(client: $0, renewedWithCredential: false) }
        cookies = client == nil ? (try? WUSTAccount.cachedSession(studentID: studentID, in: context)) ?? [] : []
    }

    func refreshNickname() async throws {
        let name = try await request(replay: .readOnly) { try await $0.fetchStudentNickname() }
        try Task.checkCancellation()
        try checkOpen()
        nickname = name
        try WUSTAccount.cacheNickname(name, studentID: studentID, in: context)
    }

    var cachedIdentityCode: CampusIdentityCode? {
        guard let identityCode, identityCode.expiresAt > .now else { return nil }
        return identityCode
    }

    func loadIdentityCode(refreshing previous: CampusIdentityCode? = nil) async throws -> CampusIdentityCode {
        try checkOpen()
        if let cachedIdentityCode, cachedIdentityCode.fetchedAt != previous?.fetchedAt {
            return cachedIdentityCode
        }
        if let identityCodeRequest { return try await identityCodeRequest.value }

        let task = Task {
            defer { identityCodeRequest = nil }
            let result = try await request { try await $0.fetchIdentityQRCode() }
            let decodingOptions = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            guard let source = CGImageSourceCreateWithData(result.imageData as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, decodingOptions) else {
                throw PersonalCenterError.invalidImage
            }
            try checkOpen()
            guard result.expiresAt > .now else { throw PersonalCenterError.invalidResponse }
            let prepared = CampusIdentityCode(image: image, sceneName: result.sceneName,
                                              fetchedAt: result.fetchedAt, expiresAt: result.expiresAt)
            identityCode = prepared
            return prepared
        }
        identityCodeRequest = task
        return try await task.value
    }

    enum ReplayPolicy {
        case never
        case readOnly
    }

    func request<Value>(
        replay: ReplayPolicy = .never, _ operation: (WUSTLoginClient) async throws -> Value
    ) async throws -> Value {
        var current = try await readySession()
        var renewals = 0
        while true {
            try checkOpen()
            do {
                let value = try await operation(current.client)
                try checkOpen()
                return value
            } catch WUSTLoginClientError.teachingSessionUnavailable {
                // WF already confirmed school SSO: teaching alone is down. Keep the session and
                // let the caller keep its cache; a renewal would only repeat the school check.
                try checkOpen()
                throw WUSTLoginClientError.teachingSessionUnavailable
            } catch where Self.isAuthenticationRejection(error) {
                try checkOpen()
                let teachingRejected = Self.isTeachingSessionRejection(error)
                if replay == .never || renewals == 2 || (renewals > 0 && current.renewedWithCredential) {
                    if teachingRejected {
                        if session?.client === current.client {
                            session = nil
                            lastRecoveryError = WUSTLoginClientError.notAuthenticated
                        }
                        throw WUSTLoginClientError.notAuthenticated
                    }
                    if case LibraryError.unexpectedStatusCode(401) = error {
                        throw LibraryError.authenticationRequired
                    }
                    throw error
                }
                current = try await readySession(
                    replacing: current.client, teachingRejected: teachingRejected, forceCredential: renewals > 0
                )
                renewals += 1
            }
        }
    }

    private static func isAuthenticationRejection(_ error: Error) -> Bool {
        switch error {
        case LibraryError.authenticationRequired, LibraryError.unexpectedStatusCode(401),
             CampusShuttleError.authenticationRequired, CampusShuttleError.unexpectedStatusCode(401),
             SecondClassError.authenticationRequired, SecondClassError.unexpectedStatusCode(401),
             PersonalCenterError.authenticationRequired, PersonalCenterError.unexpectedStatusCode(401),
             StudentAvatarError.authenticationRequired, StudentAvatarError.unexpectedStatusCode(401):
            true
        default:
            isTeachingSessionRejection(error)
        }
    }

    private static func isTeachingSessionRejection(_ error: Error) -> Bool {
        switch error {
        case WUSTLoginClientError.notAuthenticated,
             UndergraduateAuthServiceError.cookieMissing,
             UndergraduateAuthServiceError.cookieLostDuringValidation,
             UndergraduateAuthServiceError.invalidSession,
             UndergraduateAuthServiceError.sessionRedirected,
             UndergraduateAuthServiceError.unexpectedStatusCode(401),
             StudentInfoServiceError.unexpectedStatusCode(401),
             TimetableError.unexpectedStatusCode(401),
             ExamError.unexpectedStatusCode(401),
             GradeError.unexpectedStatusCode(401),
             CreditProgressError.unexpectedStatusCode(401),
             TrainingPlanError.unexpectedStatusCode(401):
            true
        default:
            false
        }
    }

    private func checkOpen() throws {
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
    }

    func retryFailedRecovery() {
        lastRecoveryError = nil
    }

    func maintainWhileActive() async {
        if nextRefreshAt > .now, !Task.isCancelled, !closed {
            if session == nil {
                _ = try? await readySession()
            } else {
                try? await request { current in
                    guard (try await current.ensureSession()).isSignedIn else {
                        throw WUSTLoginClientError.notAuthenticated
                    }
                    await updateCookies(using: current)
                }
            }
        }
        while !Task.isCancelled, !closed {
            let delay = max(nextRefreshAt.timeIntervalSinceNow, 0)
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
            guard nextRefreshAt <= .now else { continue }
            _ = try? await readySession(refresh: true)
            if nextRefreshAt <= .now {
                nextRefreshAt = .now.addingTimeInterval(Self.refreshInterval)
            }
        }
    }

    func close() {
        closed = true
        recovery?.cancel()
        if let client = abandonPendingVerificationNow() {
            Task { await client.cancelReAuthLogin() }
        }
        identityCodeRequest?.cancel()
        identityCode = nil
        cookies = []
        try? WUSTAccount.cacheSession([], studentID: studentID, in: context)
        if let client = session?.client { Task { try? await client.logout() } }
        session = nil
    }

    private func readySession(
        refresh: Bool = false,
        replacing rejectedClient: WUSTLoginClient? = nil,
        teachingRejected: Bool = false,
        forceCredential: Bool = false
    ) async throws -> AuthenticatedSession {
        try checkOpen()
        if let pendingVerification { return try await resolveVerification(pendingVerification) }
        let replacingCurrent = rejectedClient != nil && session?.client === rejectedClient
        if let session, !refresh, !replacingCurrent { return session }
        if replacingCurrent && teachingRejected { session = nil }
        if let recovery { return try await awaitRecovery(recovery) }
        if replacingCurrent { lastRecoveryError = nil }
        if let lastRecoveryError, nextRefreshAt > .now { throw lastRecoveryError }

        let task = Task {
            defer { recovery = nil }
            nextRefreshAt = .now.addingTimeInterval(Self.refreshInterval)
            do {
                let renewed = try await recover(
                    tryCachedTeachingSession: !refresh && rejectedClient == nil,
                    forceCredential: forceCredential
                )
                let snapshot = await cookieSnapshot(using: renewed.client)
                try checkOpen()
                if let snapshot { saveCookies(snapshot) }
                session = renewed
                lastRecoveryError = nil
                return renewed
            } catch {
                try checkOpen()
                // A network failure is transient: do not pin it as the reason the session is
                // unavailable, or one dropped connection would block renewal for the whole
                // refresh interval. The next request simply tries again.
                if !Self.isCancellation(error), !(error is SecondaryVerificationRequired),
                   !Self.isNetworkFailure(error) {
                    lastRecoveryError = error
                }
                throw error
            }
        }
        recovery = task
        return try await awaitRecovery(task)
    }

    private func awaitRecovery(_ task: Task<AuthenticatedSession, Error>) async throws -> AuthenticatedSession {
        do {
            return try await task.value
        } catch is SecondaryVerificationRequired where Self.isManualRefresh {
            guard let pendingVerification else { throw CancellationError() }
            return try await resolveVerification(pendingVerification)
        }
    }

    private func resolveVerification(_ model: SecondaryVerificationModel) async throws -> AuthenticatedSession {
        try checkOpen()
        guard Self.isManualRefresh else { throw SecondaryVerificationRequired(isAutomaticOTPFailure: false) }
        requestedVerificationID = model.id
        return try await waitForVerification(model)
    }

    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    /// True for failures that say nothing about whether the credentials are still valid: no
    /// route, a timeout, a broken connection. Falling through to a password or passkey login
    /// would burn a second-factor challenge on a problem the network caused, and could even
    /// register the account as signed out. The caller keeps its session and retries later.
    private static func isNetworkFailure(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost,
             .cannotConnectToHost, .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed:
            return true
        default:
            return false
        }
    }

    /// A refused or invalid certificate means the connection cannot be trusted. Unlike a network
    /// outage this must not be retried or worked around: no fallback to another credential, no
    /// relaxed TLS policy, and the reason is remembered so the failure does not repeat silently.
    private static func isSecurityFailure(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected,
             .clientCertificateRequired, .appTransportSecurityRequiresSecureConnection:
            return true
        default:
            return false
        }
    }

    private func recover(tryCachedTeachingSession: Bool, forceCredential: Bool) async throws -> AuthenticatedSession {
        var cookieFailure: Error = WUSTLoginClientError.notAuthenticated
        if tryCachedTeachingSession, cookies.contains(where: { $0.isTeachingCookie && $0.restore(at: .now) != nil }) {
            do {
                let restored = try await CampusWebSession().restore(cookies: cookies, studentID: studentID, exchangeTicket: false)
                return AuthenticatedSession(client: restored, renewedWithCredential: false)
            } catch where Self.isCancellation(error) {
                throw CancellationError()
            } catch {
                // The restore could not even reach the school: keep the session and report the
                // network problem instead of treating it as expired credentials.
                if Self.isNetworkFailure(error) { throw error }
                // A certificate problem must end here; another credential would fail the same way.
                if Self.isSecurityFailure(error) { throw error }
                cookieFailure = error
            }
        }
        try checkOpen()
        if !forceCredential, cookies.contains(where: { !$0.isTeachingCookie && $0.restore(at: .now) != nil }) {
            do {
                let exchanged = try await CampusWebSession().restore(cookies: cookies, studentID: studentID, exchangeTicket: true)
                return AuthenticatedSession(client: exchanged, renewedWithCredential: false)
            } catch where Self.isCancellation(error) {
                throw CancellationError()
            } catch {
                if Self.isNetworkFailure(error) { throw error }
                if Self.isSecurityFailure(error) { throw error }
                cookieFailure = error
            }
        }
        try checkOpen()
        if CampusNetworkPreference.silentLogin != .otp,
           let binding = try? SchoolPasskey.silentBinding(studentID: studentID) {
            let candidate = try makeCampusLoginClient(username: studentID)
            var passkeyAuthenticated = false
            do {
                return try await withTaskCancellationHandler {
                    try await SchoolPasskey.authenticate(binding: binding, studentID: studentID,
                                                         client: candidate, mode: .silentExperiment)
                    passkeyAuthenticated = true
                    try await CampusAuthentication.checkTeachingAccountIfAvailable(using: candidate, studentID: studentID)
                    try checkOpen()
                    return AuthenticatedSession(client: candidate, renewedWithCredential: true)
                } onCancel: {
                    Task { try? await candidate.logout() }
                }
            } catch where Self.isCancellation(error) {
                throw CancellationError()
            } catch {
                if Self.isNetworkFailure(error) || Self.isSecurityFailure(error) { throw error }
                // The key was accepted: a later teaching check failing does not make the
                // sign-in incomplete, so no second factor is added on top of a valid passkey.
                if !passkeyAuthenticated, let challenge = await candidate.pendingReAuthChallenge {
                    throw try await hold(candidate, challenge: challenge,
                                         isAutomaticOTPFailure: error is WUSTLoginClient.OTPVerificationError)
                }
                try? await candidate.logout()
                cookieFailure = error
            }
        }
        try checkOpen()
        guard let password = try WUSTAccount.savedPassword(studentID: studentID, in: context) else {
            if Self.isTeachingSessionRejection(cookieFailure) { throw WUSTLoginClientError.notAuthenticated }
            throw cookieFailure
        }
        let loggedIn = try await loginWithSavedPassword(password)
        return AuthenticatedSession(client: loggedIn, renewedWithCredential: true)
    }

    private func loginWithSavedPassword(_ password: String) async throws -> WUSTLoginClient {
        for attempt in 1...Self.maximumRenewalAttempts {
            try checkOpen()
            let candidate = try makeCampusLoginClient(username: studentID)
            do {
                return try await withTaskCancellationHandler {
                    guard (try await candidate.loginWithAuthServer(password: password, maxSliderAttempts: 1)).isSignedIn else {
                        throw AuthServerLoginError.loginNotCompleted
                    }
                    try await CampusAuthentication.checkTeachingAccountIfAvailable(using: candidate, studentID: studentID)
                    return candidate
                } onCancel: {
                    Task { try? await candidate.logout() }
                }
            } catch AuthServerCredentialError.invalidCredentials, WUSTLoginClientError.studentIDMismatch {
                throw WUSTLoginClientError.notAuthenticated
            } catch where Self.isCancellation(error) {
                throw CancellationError()
            } catch {
                if Self.isNetworkFailure(error) || Self.isSecurityFailure(error) { throw error }
                if let challenge = await candidate.pendingReAuthChallenge {
                    throw try await hold(
                        candidate, challenge: challenge,
                        isAutomaticOTPFailure: error is WUSTLoginClient.OTPVerificationError
                    )
                }
                switch error as? SliderCaptchaError {
                case .noReliableMatch, .rejected, .challengeRefreshLimitExceeded:
                    guard attempt < Self.maximumRenewalAttempts else { throw error }
                    try await Task.sleep(for: .seconds(attempt))
                default:
                    if error as? AuthServerLoginError == .loginNotCompleted ||
                        error as? AuthServerLoginError == .teachingSessionNotEstablished ||
                        Self.isTeachingSessionRejection(error) {
                        throw WUSTLoginClientError.notAuthenticated
                    }
                    throw error
                }
            }
        }
        throw WUSTLoginClientError.notAuthenticated
    }

    // MARK: - Secondary verification (human step during background recovery)

    /// Keeps the client whose password was accepted and parks the pending recovery on it.
    /// Automatic callers stop at `SecondaryVerificationRequired`. A manual refresh can
    /// present the held challenge and wait for the same client.
    private func hold(
        _ client: WUSTLoginClient, challenge: AuthServerReAuthChallenge, isAutomaticOTPFailure: Bool
    ) async throws -> SecondaryVerificationRequired {
        try checkOpen()
        // Any earlier challenge (should not exist) is terminated so only one is ever pending.
        await abandonPendingVerification()
        // The callbacks identify *this* challenge by the id the model is initialised with, so a
        // callback from an old challenge can never act on a newer one. The id is created first so
        // the closures do not need to capture the model before it exists.
        let modelID = UUID()
        let model = SecondaryVerificationModel(id: modelID, client: client, challenge: challenge, source: .recovery,
                                               account: studentID) { [weak self] in
            Task { await self?.resumePendingVerification(id: modelID) }
        } onCancelled: { [weak self] in
            Task { await self?.abandonPendingVerification(id: modelID) }
        }
        pendingVerification = model
        // A human step is in progress, not an error to remember: never let a stale
        // `SecondaryVerificationRequired` block later retries.
        lastRecoveryError = nil
        return SecondaryVerificationRequired(isAutomaticOTPFailure: isAutomaticOTPFailure)
    }

    /// Suspends until the human completes, cancels or the session closes. Resumes with the
    /// authenticated client so the original request continues on the same cookies.
    private func waitForVerification(_ model: SecondaryVerificationModel) async throws -> AuthenticatedSession {
        try checkOpen()
        guard pendingVerification === model else { throw SecondaryVerificationRequired(isAutomaticOTPFailure: false) }
        nextRefreshAt = .now.addingTimeInterval(Self.refreshInterval)
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard pendingVerification === model, !closed else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                verificationWaiters.append(VerificationWaiter(id: id, continuation: continuation))
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: id) }
        }
    }

    /// Cancelling one *request* must not abandon the challenge: other requests may still
    /// complete it. Only that waiter is removed; the model stays for the UI.
    private func cancelWaiter(id: UUID) async {
        guard let index = verificationWaiters.firstIndex(where: { $0.id == id }) else { return }
        verificationWaiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    /// Resumes all waiters with `result`, and returns them.
    private func drainWaiters() -> [VerificationWaiter] {
        let waiters = verificationWaiters
        verificationWaiters = []
        return waiters
    }

    /// Called after the sheet verified on the same client. `id` guards against an old model
    /// calling back after the challenge it belonged to was replaced.
    func resumePendingVerification(id: UUID) async {
        guard let model = pendingVerification, model.id == id, !closed else { return }
        // The generation stays "pending" until the snapshot is read, so no request starts a new
        // login in between and `abandon` can still find this model.
        do {
            let snapshot = await cookieSnapshot(using: model.client)
            try checkOpen()
            guard pendingVerification === model, model.id == id else { return }
            if let snapshot { saveCookies(snapshot) }
            let renewed = AuthenticatedSession(client: model.client, renewedWithCredential: true)
            session = renewed
            pendingVerification = nil
            lastRecoveryError = nil
            for waiter in drainWaiters() { waiter.continuation.resume(returning: renewed) }
        } catch {
            guard pendingVerification === model else { return }
            for waiter in drainWaiters() { waiter.continuation.resume(throwing: error) }
        }
    }

    /// Cancelled in the sheet, or the session is closing (sign-out / account switch). The model
    /// is marked terminal and the *same* client discards the challenge, so an in-flight request
    /// can neither continue nor persist a token, and a late result cannot revive the session.
    func abandonPendingVerification(id: UUID? = nil) async {
        guard let model = pendingVerification else {
            // Nothing pending: make sure no stale waiter lingers from an earlier challenge.
            for waiter in drainWaiters() { waiter.continuation.resume(throwing: CancellationError()) }
            return
        }
        if let id, model.id != id { return }
        // Detach first so no new waiter attaches while the client is being told to cancel.
        pendingVerification = nil
        for waiter in drainWaiters() { waiter.continuation.resume(throwing: CancellationError()) }
        await model.terminate()
    }

    /// Synchronous part for `close()`: detaches the model, marks it terminal and fails the
    /// waiters. Returns the client that must still be told to cancel (done by `close()`).
    @discardableResult
    private func abandonPendingVerificationNow() -> WUSTLoginClient? {
        guard let model = pendingVerification else {
            for waiter in drainWaiters() { waiter.continuation.resume(throwing: CancellationError()) }
            return nil
        }
        pendingVerification = nil
        for waiter in drainWaiters() { waiter.continuation.resume(throwing: CancellationError()) }
        // Mark terminal synchronously (cancels in-flight model task); the client cancel follows.
        model.terminateNow()
        return model.client
    }

    private func cookieSnapshot(using client: WUSTLoginClient) async -> [CampusCookie]? {
        try? await client.withSchoolSession { session in
            (session.configuration.httpCookieStorage?.cookies ?? []).compactMap(CampusCookie.init)
        }
    }

    private func updateCookies(using client: WUSTLoginClient) async {
        guard let snapshot = await cookieSnapshot(using: client),
              !closed, session?.client === client else { return }
        saveCookies(snapshot)
    }

    private func saveCookies(_ snapshot: [CampusCookie]) {
        guard snapshot != cookies else { return }
        do {
            try WUSTAccount.cacheSession(snapshot, studentID: studentID, in: context)
            cookies = snapshot
        } catch {
            // Retry saving on the next foreground session check.
        }
    }
}

@MainActor
private final class CampusWebSession: NSObject, WKNavigationDelegate {
    private static let teachingURL = URL(string: "https://bkjx.wust.edu.cn/jsxsd/")!
    /// Only created after `restore` has usable cookies. Its storage lives for the duration
    /// of the restore and is then discarded; no hidden WebView is kept by CampusSession.
    private lazy var webView: WKWebView? = UndergraduateWebLogin.makeWebView()
    private var navigation: CheckedContinuation<Result<Void, Error>, Error>?
    private var timeout: Task<Void, Never>?

    func restore(cookies: [CampusCookie], studentID: String, exchangeTicket: Bool) async throws -> WUSTLoginClient {
        try Task.checkCancellation()
        let usable = cookies.filter { !exchangeTicket || !$0.isTeachingCookie }
            .compactMap { $0.restore(at: .now) }
        guard !usable.isEmpty else { throw WUSTLoginClientError.notAuthenticated }

        // This is the first access to the lazy browser: no WebKit work occurs when
        // CampusWebSession is constructed or when there are no usable cookies.
        guard let webView else { throw WUSTLoginClientError.notAuthenticated }
        defer { teardown() }
        let store = webView.configuration.websiteDataStore.httpCookieStore
        for cookie in usable { await store.setCookie(cookie) }
        try Task.checkCancellation()
        let hasTeachingCookie = !exchangeTicket && cookies.contains {
            $0.isTeachingCookie && $0.restore(at: .now) != nil
        }
        try await navigate(to: hasTeachingCookie ? Self.teachingURL : UndergraduateWebLogin.url)

        let client = try makeCampusLoginClient(username: studentID)
        do {
            guard (try await UndergraduateWebLogin.complete(in: webView, using: client)).isSignedIn else {
                throw WUSTLoginClientError.notAuthenticated
            }
            try await CampusAuthentication.checkTeachingAccountIfAvailable(using: client, studentID: studentID)
        } catch UndergraduateAuthServiceError.cookieMissing,
                UndergraduateAuthServiceError.teachingCookieNotReceived,
                UndergraduateAuthServiceError.teachingCookieScopeMismatch,
                UndergraduateAuthServiceError.cookieCopyFailed,
                UndergraduateAuthServiceError.cookieLostDuringValidation,
                UndergraduateAuthServiceError.sessionRedirected,
                UndergraduateAuthServiceError.invalidSession,
                AuthServerLoginError.gatewayVerificationRequired {
            throw WUSTLoginClientError.notAuthenticated
        }
        return client
    }

    private func navigate(to url: URL) async throws {
        try Task.checkCancellation()
        guard let navigationWebView = webView else { throw WUSTLoginClientError.notAuthenticated }
        let request = URLRequest(url: url)
        let result: Result<Void, Error>
        do {
            result = try await withTaskCancellationHandler(
                operation: {
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Result<Void, Error>, Error>) in
                        guard navigation == nil else {
                            continuation.resume(throwing: WUSTLoginClientError.notAuthenticated)
                            return
                        }
                        navigation = continuation
                        navigationWebView.navigationDelegate = self
                        timeout = Task { [weak self] in
                            do {
                                try await Task.sleep(for: .seconds(20))
                                self?.finish(.failure(URLError(.timedOut)))
                            } catch {}
                        }
                        navigationWebView.load(request)
                    }
                },
                onCancel: {
                    Task { @MainActor in self.finish(.failure(CancellationError())) }
                }
            )
        } catch {
            teardown()
            throw error
        }
        try result.get()
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        // The continuation may already have completed (timeout/cancellation/redirect).
        // Stop any late navigation rather than allowing it to finish on an abandoned session.
        guard navigation != nil else { return .cancel }
        guard action.targetFrame?.isMainFrame == true else { return .cancel }
        guard let url = action.request.url, url.scheme == "https",
              url.port == nil || url.port == 443,
              let host = url.host, ["auth.wust.edu.cn", "bkjx.wust.edu.cn"].contains(host) else {
            finish(.failure(WUSTLoginClientError.notAuthenticated))
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didFinish _: WKNavigation!) {
        guard navigation != nil else { return }
        if let url = webView.url, url.host == "bkjx.wust.edu.cn",
           url.path == "/jsxsd" || url.path.hasPrefix("/jsxsd/") {
            finish(.success(()))
        } else {
            finish(.failure(WUSTLoginClientError.notAuthenticated))
        }
    }

    func webView(_ webView: WKWebView, didFail _: WKNavigation!, withError error: Error) {
        guard navigation != nil else { return }
        finish(.failure(error))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation _: WKNavigation!, withError error: Error) {
        guard navigation != nil else { return }
        finish(.failure(error))
    }

    /// Drop the delegate and stop loading even on the success path: `complete` only needs
    /// cookies already in the data store, and no navigation should outlive the restore.
    private func teardown() {
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        timeout?.cancel()
        timeout = nil
    }

    deinit {
        // WebKit must be touched on the main actor. This object is main-actor isolated,
        // so teardown here cannot safely access the browser after the task has resumed.
        timeout?.cancel()
    }

    private func finish(_ result: Result<Void, Error>) {
        guard let continuation = navigation else { return }
        navigation = nil
        timeout?.cancel()
        timeout = nil
        // Stop/detach synchronously before resuming; the defer in `restore` also tears
        // down on the success path, but failure/cancellation may leave this task early.
        teardown()
        continuation.resume(returning: result)
    }
}
