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
        static func options(hasPasskey: Bool, hasOTP: Bool) -> [SilentLogin] {
            switch (hasPasskey, hasOTP) {
            case (true, true): [.automatic, .passkey, .otp]
            case (true, false): [.passkey]
            case (false, true): [.otp]
            case (false, false): []
            }
        }
        var title: String {
            switch self {
            case .automatic: "自动"
            case .passkey: "通行密钥"
            case .otp: "OTP"
            }
        }
    }
    static let silentLoginKey = "campusSilentLogin"
    static var silentLogin: SilentLogin {
        get { SilentLogin(rawValue: UserDefaults.standard.string(forKey: silentLoginKey) ?? "") ?? .automatic }
    }

    static func hasConfirmedOTP(studentID: String) async -> Bool {
        guard let client = try? makeCampusLoginClient(username: studentID) else { return false }
        if case .configured = await client.otpStatus() { return true }
        return false
    }
}

/// Resolve the setting at the time of access so an existing login client cannot
/// move an OTP secret back to the previous keychain scope after a settings change.
nonisolated struct CampusOTPSecretStore: OTPSecretStore {
    // Serialize preference changes with reads because WF can migrate a record on load.
    private static let lock = NSLock()

    static func syncKey(_ account: String) -> String { "campusOTPICloudSync.v1.\(account)" }

    static func syncEnabled(for account: String, defaults: UserDefaults = .standard) -> Bool {
        // The old global setting is a read-only fallback for accounts without an override.
        defaults.object(forKey: syncKey(account)) as? Bool
            ?? defaults.object(forKey: "campusOTPICloudSync") as? Bool
            ?? true
    }

    static func setSynchronization(_ enabled: Bool, for account: String, defaults: UserDefaults = .standard) throws {
        guard !account.isEmpty else { return }
        try lock.withLock {
            let current = syncEnabled(for: account, defaults: defaults)
            let host = WUSTLoginClient.otpHost
            if current != enabled,
               let secret = try KeychainOTPSecretStore(synchronised: current).load(account: account, host: host) {
                try KeychainOTPSecretStore(synchronised: enabled).save(secret, account: account, host: host)
            }
            defaults.set(enabled, forKey: syncKey(account))
        }
    }

    func load(account: String, host: String) throws -> OTPSecret? {
        try Self.lock.withLock {
            try KeychainOTPSecretStore(synchronised: Self.syncEnabled(for: account)).load(account: account, host: host)
        }
    }

    func save(_ secret: OTPSecret, account: String, host: String) throws {
        try Self.lock.withLock {
            try KeychainOTPSecretStore(synchronised: Self.syncEnabled(for: account)).save(secret, account: account, host: host)
        }
    }

    func delete(account: String, host: String) throws {
        try Self.lock.withLock {
            try KeychainOTPSecretStore(synchronised: Self.syncEnabled(for: account)).delete(account: account, host: host)
        }
    }
}

nonisolated func makeCampusLoginClient(username: String, site: SchoolLoginDestination = .teaching) throws -> WUSTLoginClient {
    let verifyProfile = site != .teaching
    let allowsIPv6 = UserDefaults.standard.bool(forKey: CampusNetworkPreference.allowsIPv6Key)
    let diagnostics: @Sendable (LoginSessionDiagnostic) -> Void = { event in
        LoginDiagnostics.sessionEvent(event)
        #if DEBUG
        let logger = Logger(subsystem: "top.listfx.FiveEggs", category: "Login")
        if event.stage == .authenticationResponse || event.stage == .authenticationRedirect {
            let line = "\(event.stage.rawValue) HTTP=\(event.statusCode.map(String.init) ?? "-") host=\(event.host ?? "-") redirect=\(event.redirectHost ?? "-")"
            Task { @MainActor in LoginDiagnostics.record(line) }
        }
        if let status = event.statusCode, (300..<400).contains(status),
           event.stage == .authenticationResponse || event.stage == .authenticationRedirect {
            // Preserve only endpoints: query strings can contain CAS tickets or tokens.
            let line = "\(event.stage.rawValue) HTTP \(status) \(event.scheme ?? "-")://\(event.host ?? "-")\(event.path ?? "-") -> \(event.redirectScheme ?? "-")://\(event.redirectHost ?? "-")\(event.redirectPath ?? "-")"
            logger.notice("[WUSTSession] \(line, privacy: .public)")
            Task { @MainActor in ShuttleDiagnostics.record(line) }
        }
        switch event.stage {
        case .receivedCookies, .copiedCookies, .cookieReadBeforeValidation, .sessionCheckResponse, .studentInfoResponse:
            let scopes = event.storedCookieScopes.map { "\($0.domain)\($0.path)" }.joined(separator: ",")
            let line = "session \(event.stage.rawValue) HTTP \(event.statusCode ?? 0) \(event.host ?? "-")\(event.path ?? "-") scopes=[\(scopes)]"
            Task { @MainActor in ShuttleDiagnostics.record(line) }
        default: break
        }
        switch event.stage {
        case .shuttlePortalSSOResponse, .shuttlePortalProfileResponse, .shuttlePortalCardResponse:
            let stage = event.stage.rawValue
            let status = event.statusCode.map(String.init) ?? "-"
            let host = event.host ?? "-"
            let line = "\(stage) HTTP \(status) \(host)"
            logger.notice("[WUSTSession] \(line, privacy: .public)")
            Task { @MainActor in ShuttleDiagnostics.record(line) }
            return
        default:
            break
        }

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
        #endif
    }
    return try WUSTLoginClient(username: username, allowsIPv6: allowsIPv6, reuseTeachingReads: true,
                               verifySiteLoginWithProfile: verifyProfile, otpSecretStore: CampusOTPSecretStore(),
                               sessionDiagnostics: AppDebug.enabled ? diagnostics : nil)
}

/// Separate from the high-volume teaching cookie trace. Never persist raw errors,
/// associated strings, challenge data, URLs, or student identifiers.
@MainActor
enum LoginDiagnostics {
    @TaskLocal nonisolated static var requestID: String?

    #if DEBUG
    private static let logger = Logger(subsystem: "top.listfx.FiveEggs", category: "Login")
    private static let key = "campus.login.diagnostics"

    static func record(_ event: String) {
        let stamp = Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .colon))
        let line = "\(stamp) [\(requestID ?? "-")] \(event)"
        logger.debug("\(line, privacy: .public)")
        let defaults = UserDefaults.standard
        let entries = defaults.stringArray(forKey: key) ?? []
        defaults.set(Array((entries + [line]).suffix(200)), forKey: key)
    }
    #endif

    // Only fixed stage names and status flags belong in the export. Never include
    // URLs, cookie contents, server messages or arbitrary parser field names.
    nonisolated static func sessionEvent(_ event: LoginSessionDiagnostic) {
        guard AppDebug.enabled, let id = requestID else { return }
        switch event.stage {
        case .authenticationRedirect, .authenticationResponse, .sessionCheckResponse, .studentInfoResponse:
            AppDebug.log("[\(id)] login.\(event.stage.rawValue) HTTP=\(event.statusCode.map(String.init) ?? "-") redirect=\(event.redirectHost != nil)")
        case .receivedCookies, .copiedCookies, .cookieReadBeforeValidation, .cookieReadAfterValidation:
            AppDebug.log("[\(id)] login.\(event.stage.rawValue) hasStudentCookie=\(event.hasStudentInfoCookie)")
        default: break
        }
    }

    static func attempt(_ method: StaticString, id: UUID = UUID(), _ body: () async -> Void) async {
        guard AppDebug.enabled else { return await body() }
        await $requestID.withValue(String(id.uuidString.prefix(8))) {
            var trace = AppDebug.Trace("login.\(method)", id: id)
            defer {
                trace?.result("ended")
                trace?.finish()
            }
            await body()
        }
    }

    static func event(_ stage: StaticString, error: Error? = nil) {
        guard AppDebug.enabled else { return }
        let reason = error.map { " failed \(failure($0)) code=\(($0 as NSError).code)" } ?? ""
        AppDebug.log("[\(requestID ?? "-")] login.\(stage)\(reason)")
    }

    nonisolated static func failure(_ error: Error) -> String {
        let reason: String
        switch error {
        case let error as URLError:
            switch error.code {
            case .timedOut: reason = "timedOut"
            case .notConnectedToInternet: reason = "offline"
            case .networkConnectionLost: reason = "networkConnectionLost"
            case .cannotFindHost, .dnsLookupFailed: reason = "dnsLookupFailed"
            case .cannotConnectToHost: reason = "cannotConnectToHost"
            case .secureConnectionFailed: reason = "secureConnectionFailed"
            case .cancelled: reason = "cancelled"
            default: reason = "code=\(error.code.rawValue)"
            }
        case AuthServerReAuthError.smsNotSent: reason = "smsNotSent"
        case AuthServerReAuthError.rejected: reason = "rejected"
        case AuthServerReAuthError.challengeExpired: reason = "challengeExpired"
        case AuthServerReAuthError.methodUnavailable: reason = "methodUnavailable"
        case AuthServerReAuthError.methodNotSupported: reason = "methodNotSupported"
        case AuthServerReAuthError.unexpectedMethod: reason = "unexpectedMethod"
        case WUSTLoginClient.OTPVerificationError.attemptsExhausted: reason = "attemptsExhausted"
        case WUSTLoginClient.OTPVerificationError.rejectedByServer: reason = "rejectedByServer"
        case SliderCaptchaError.invalidImage: reason = "invalidImage"
        case SliderCaptchaError.invalidGeometry: reason = "invalidGeometry"
        case SliderCaptchaError.noReliableMatch: reason = "noReliableMatch"
        case SliderCaptchaError.challengeRefreshLimitExceeded: reason = "challengeRefreshLimitExceeded"
        case SliderCaptchaError.encryptionFailed: reason = "encryptionFailed"
        case SliderCaptchaError.invalidResponse: reason = "invalidResponse"
        case SliderCaptchaError.rejected: reason = "rejected"
        case SliderCaptchaError.invalidAttempts: reason = "invalidAttempts"
        case SliderCaptchaError.unexpectedStatusCode(let status),
             AuthServerLoginError.unexpectedStatusCode(let status),
             PersonalCenterError.unexpectedStatusCode(let status),
             TimetableError.unexpectedStatusCode(let status),
             UndergraduateAuthServiceError.unexpectedStatusCode(let status),
             GradeError.unexpectedStatusCode(let status), ExamError.unexpectedStatusCode(let status),
             StudentInfoServiceError.unexpectedStatusCode(let status):
            reason = "unexpectedStatusCode HTTP=\(status)"
        case AuthServerCredentialError.invalidCredentials: reason = "invalidCredentials"
        case AuthServerCredentialError.accountFrozen: reason = "accountFrozen"
        case AuthServerLoginError.responseFailure(let failure): reason = "responseFailure.\(failure)"
        case WUSTLoginClientError.staleVerification: reason = "staleVerification"
        case WUSTLoginClientError.verificationMethodMismatch: reason = "verificationMethodMismatch"
        case WUSTLoginClientError.verificationNotPending: reason = "verificationNotPending"
        case AuthServerPasskeyError.invalidChallenge: reason = "invalidChallenge"
        case AuthServerPasskeyError.invalidRelyingParty: reason = "invalidRelyingParty"
        case AuthServerPasskeyError.invalidCredentialList: reason = "invalidCredentialList"
        case AuthServerPasskeyError.unexpectedRedirect: reason = "unexpectedRedirect"
        case AuthServerPasskeyError.responseTooLarge, PersonalCenterError.responseTooLarge,
             TimetableError.responseTooLarge, GradeError.responseTooLarge, ExamError.responseTooLarge:
            reason = "responseTooLarge"
        case LibraryError.payloadFailure(let failure): reason = "payloadFailure.\(failure)"
        case AuthServerLoginError.invalidInput: reason = "invalidInput"
        case AuthServerLoginError.invalidForm: reason = "invalidForm"
        case AuthServerLoginError.invalidResponse, PersonalCenterError.invalidResponse,
             AuthServerPasskeyError.invalidResponse: reason = "invalidResponse"
        case AuthServerLoginError.loginNotCompleted: reason = "loginNotCompleted"
        case AuthServerLoginError.teachingSessionNotEstablished: reason = "teachingSessionNotEstablished"
        case AuthServerLoginError.gatewayVerificationRequired: reason = "gatewayVerificationRequired"
        case AuthServerLoginError.smsCodeRejected: reason = "smsCodeRejected"
        case AuthServerLoginError.reAuthRequired: reason = "reAuthRequired"
        case AuthServerPasskeyError.invalidBinding: reason = "invalidBinding"
        case AuthServerPasskeyError.invalidAssertion: reason = "invalidAssertion"
        case AuthServerPasskeyError.unavailable, PersonalCenterError.unavailable: reason = "unavailable"
        case PersonalCenterError.authenticationRequired: reason = "authenticationRequired"
        case PersonalCenterError.invalidScene: reason = "invalidScene"
        case PersonalCenterError.invalidImage: reason = "invalidImage"
        case PersonalCenterError.rejected: reason = "rejected"
        case UndergraduateAuthServiceError.cookieMissing: reason = "cookieMissing"
        case UndergraduateAuthServiceError.cookieLostDuringValidation: reason = "cookieLostDuringValidation"
        case UndergraduateAuthServiceError.invalidSession: reason = "invalidSession"
        case UndergraduateAuthServiceError.sessionRedirected: reason = "sessionRedirected"
        case StudentInfoParserError.tableNotFound: reason = "tableNotFound"
        case StudentInfoParserError.fieldNotFound(let field):
            let known = ["学号：", "院系：", "专业：", "班级：", "姓名", "性别", "出生日期", "籍贯", "民族", "身份证编号"]
            let safeField = known.first(where: { $0 == field }) ?? "unknown"
            reason = "fieldNotFound field=\(safeField)"
        case StudentInfoServiceError.authenticationRequired, ExamError.authenticationRequired,
             GradeError.authenticationRequired, CreditProgressError.authenticationRequired,
             TrainingPlanError.authenticationRequired, TimetableError.authenticationRequired: reason = "authenticationRequired"
        case GradeError.invalidTableStructure, ExamError.invalidTableStructure: reason = "invalidTableStructure"
        case GradeError.unsupportedForm, ExamError.unsupportedForm: reason = "unsupportedForm"
        case GradeError.formNotFound, ExamError.formNotFound: reason = "formNotFound"
        case GradeError.tableNotFound, ExamError.tableNotFound: reason = "tableNotFound"
        case TimetableError.unexpectedRedirect: reason = "unexpectedRedirect"
        case WUSTLoginClientError.studentIDMismatch: reason = "studentIDMismatch"
        case WUSTLoginClientError.teachingSessionUnavailable: reason = "teachingSessionUnavailable"
        case WUSTLoginClientError.notAuthenticated: reason = "notAuthenticated"
        case WUSTLoginClientError.operationInProgress: reason = "operationInProgress"
        default: reason = "code=\((error as NSError).code)"
        }
        return "\(type(of: error)).\(reason)"
    }
}

@MainActor
enum ShuttleDiagnostics {
    static func record(_ event: @autoclosure () -> String) {
        #if DEBUG
        let key = "campus.shuttle.diagnostics"
        let defaults = UserDefaults.standard
        let line = "\(Date.now.ISO8601Format()) \(event())"
        let entries = defaults.stringArray(forKey: key) ?? []
        defaults.set(Array((entries + [line]).suffix(60)), forKey: key)
        #endif
    }
}

nonisolated struct CampusCookie: Codable, Equatable, Sendable {
    let name: String
    let value: String
    let domain: String
    let path: String
    let expires: Date?
    let isHTTPOnly: Bool
    let sameSite: String?

    var serviceSite: SchoolLoginDestination? {
        switch host {
        case "libsys.wust.edu.cn": .library
        case "xg.wust.edu.cn": .secondClass
        case "portal.wust.edu.cn", "portaltest.wust.edu.cn": .campusShuttle
        default: nil
        }
    }
    var isTeachingCookie: Bool { host == "bkjx.wust.edu.cn" }
    var isSchoolAuthenticationCookie: Bool { host == "auth.wust.edu.cn" || host == "wust.edu.cn" }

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
        serviceSite != nil || isTeachingCookie || isSchoolAuthenticationCookie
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
    var automaticRecoveryFailure: AutomaticReAuthFailure? = nil
}

@MainActor
@Observable
final class CampusSession {
    let campusCard: CampusCardSession
    @TaskLocal static var isManualRefresh = false
    private static let refreshInterval: TimeInterval = 50 * 60
    private static let maximumRenewalAttempts = 3

    private struct AuthenticatedSession {
        let client: WUSTLoginClient
        let renewedWithCredential: Bool
    }

    @ObservationIgnored let cache: CampusCache
    var evaluationBatches: [EvaluationBatch]?
    var hasOpenEvaluation = false
    @ObservationIgnored var evaluationWindows: [EvaluationWindow]?
    @ObservationIgnored var nextEvaluationCheck: Date?
    @ObservationIgnored var evaluationRequest: Task<[EvaluationBatch], Error>?
    @ObservationIgnored var checkingEvaluations = false
    @ObservationIgnored let customExams: CustomExamStore
    @ObservationIgnored let zhihuishu: ZhihuishuSession
    @ObservationIgnored let pta: PTASession
    @ObservationIgnored let educg: EducgSession
    @ObservationIgnored let weLearn: WeLearnSession
    @ObservationIgnored let studentID: String
    @ObservationIgnored private let context: ModelContext
    private var session: AuthenticatedSession?
    @ObservationIgnored private var cookies: [CampusCookie]
    @ObservationIgnored private var personalCookies: [CampusCookie]
    @ObservationIgnored private var personalRestore: Task<Void, Error>?
    @ObservationIgnored private var shuttlePortalStore: WKWebsiteDataStore?
    @ObservationIgnored private var recovery: Task<AuthenticatedSession, Error>?
    /// A login whose password was accepted but the school demands a second factor. The client
    /// keeps its cookies and the challenge; `verificationWaiters` resume once it completes.
    private(set) var pendingVerification: SecondaryVerificationModel?
    private var requestedVerificationID: UUID?
    var requestedVerification: SecondaryVerificationModel? {
        guard let pendingVerification, pendingVerification.id == requestedVerificationID else { return nil }
        return pendingVerification
    }
    private let verificationWaiters = VerificationQueue<AuthenticatedSession>()
    private let identityCodes = IdentityCodeService()
    private let profile: CampusProfileService
    var nickname: String? { profile.nickname }
    @ObservationIgnored private var nextRefreshAt = Date.now.addingTimeInterval(refreshInterval)
    @ObservationIgnored private var lastRecoveryError: (error: Error, until: Date)?
    // Only a new login session may resume automatic authentication after a confirmed lock.
    @ObservationIgnored private var accountFrozen = false
    // A new campus login creates a new session. Until then, never resubmit a
    // rejected password, even when a manual refresh clears the recovery delay.
    @ObservationIgnored private var savedPasswordRejected = false
    @ObservationIgnored private let sites: SchoolSiteSessions
    @ObservationIgnored private var offeredLibraryLogin = false
    @ObservationIgnored private var verificationSite: SchoolLoginDestination = .teaching
    @ObservationIgnored private var closed = false

    init(studentID: String, context: ModelContext, client: WUSTLoginClient? = nil) {
        self.studentID = studentID
        campusCard = CampusCardSession(studentID: studentID)
        sites = SchoolSiteSessions(username: studentID)
        cache = CampusCache(studentID: studentID)
        customExams = CustomExamStore(studentID: studentID)
        zhihuishu = ZhihuishuSession(studentID: studentID)
        pta = PTASession(studentID: studentID)
        educg = EducgSession(studentID: studentID)
        weLearn = WeLearnSession(studentID: studentID)
        self.context = context
        profile = CampusProfileService(cached: try? WUSTAccount.cachedNickname(studentID: studentID, in: context)) {
            try WUSTAccount.cacheNickname($0, studentID: studentID, in: context)
        }
        session = client.map { AuthenticatedSession(client: $0, renewedWithCredential: false) }
        let cached = (try? WUSTAccount.sessionSnapshot(studentID: studentID, in: context)) ?? .init()
        cookies = client == nil ? cached.campus : cached.campus.filter { $0.serviceSite == .library }
        personalCookies = client == nil ? cached.personal : []
        #if DEBUG
        do {
            let mode = try SchoolPasskey.mode(studentID: studentID)
            ShuttleDiagnostics.record("credential preference=\(CampusNetworkPreference.silentLogin.rawValue), passkeyMode=\(mode?.rawValue ?? "missing")")
        } catch {
            ShuttleDiagnostics.record("passkey binding read failed: type=\(String(reflecting: type(of: error))), code=\((error as NSError).code)")
        }
        #endif
    }

    private static func usesServiceTicket(_ site: SchoolLoginDestination) -> Bool {
        site == .secondClass || site == .campusShuttle || site == .library
    }

    private func withSiteClient<Value: Sendable>(
        _ site: SchoolLoginDestination,
        perform body: (WUSTLoginClient) async throws -> Value
    ) async throws -> Value {
        try checkOpen()
        guard !accountFrozen else { throw AuthServerCredentialError.accountFrozen }
        if site == .personalCenter, pendingVerification == nil {
            try await restorePersonalCenterIfNeeded()
            try checkOpen()
            guard !accountFrozen else { throw AuthServerCredentialError.accountFrozen }
        }
        let current: WUSTLoginClient
        if let client = sites.client(for: site) {
            current = client
        } else if let pendingVerification {
            // Don't spend a site's attempt or present another site's challenge.
            guard verificationSite == site || verificationSite == .teaching else {
                throw WUSTLoginClientError.operationInProgress
            }
            current = try await resolveVerification(pendingVerification).client
        } else if let recovery {
            current = try await awaitRecovery(recovery).client
        } else if let client = session?.client {
            current = client
        } else if site != .personalCenter && !Self.usesServiceTicket(site) {
            // WF can probe these sites without first initiating a teaching login.
            current = try makeCampusLoginClient(username: studentID)
        } else {
            // A tool opened during cold start joins the same school recovery as the timetable.
            current = try await readySession().client
        }
        try checkOpen()
        do {
            let value = try await AppDebug.measure("site.\(site) \(Value.self)") {
                try await body(current)
            }
            if site == .personalCenter, let owner = sites.client(for: site) {
                await updatePersonalCookies(using: owner)
            }
            try checkOpen()
            return value
        } catch AuthServerCredentialError.accountFrozen {
            accountFrozen = true
            throw AuthServerCredentialError.accountFrozen
        }
    }

    private func siteRead<Value: Sendable>(
        _ site: SchoolLoginDestination,
        _ query: @Sendable (WUSTLoginClient) async throws -> Value
    ) async throws -> Value {
        try await withSiteClient(site) { current in
            let scoped = Self.usesServiceTicket(site)
            if scoped { try await restoreServiceIfNeeded(site, using: current) }
            return try await sites.read(site, using: current, authenticate: {
                try await self.authenticateSite($0)
            }) { owner in
                let result = try await query(owner)
                // A manual sign-in can replace the reader while the request is in flight.
                if scoped { await self.updateService(site, using: owner) }
                return result
            }
        }
    }

    // The timetable and tools only need local data. Read the photo with the nickname on the profile tab.
    func refreshDisplayProfile() async throws -> StudentAvatar? {
        let display = try await siteRead(.personalCenter) { try await $0.fetchStudentDisplayProfile() }
        try checkOpen()
        try await profile.refresh { display.nickname }
        guard let image = StudentAvatar(data: display.avatar) else { return nil }
        try WUSTAccount.cacheAvatar(display.avatar, studentID: studentID, in: context)
        return image
    }

    var cachedIdentityCode: CampusIdentityCode? { identityCodes.cached }

    func identityCodePrefetchDate(for current: CampusIdentityCode) -> Date {
        identityCodes.prefetchDate(for: current)
    }

    func loadIdentityCode(refreshing previous: CampusIdentityCode? = nil) async throws -> CampusIdentityCode {
        try checkOpen()
        return try await identityCodes.load(refreshing: previous) { [self] in
            // WF retries preparation only. Never replay the code issuance.
            let result = try await withSiteClient(.personalCenter) { current in
                #if DEBUG
                LoginDiagnostics.record("identity.prepare source=\(sites.client(for: .personalCenter) === current ? "personalCenter" : "shared")")
                #endif
                return try await current.fetchIdentityQRCode { destination in
                    #if DEBUG
                    await LoginDiagnostics.record("identity.prepare authenticationRequired, requesting renewal")
                    #endif
                    let renewed = try await self.sites.renew(destination, replacing: current) {
                        try await self.authenticateSite(destination)
                    }
                    #if DEBUG
                    await LoginDiagnostics.record("identity.renew returned, retrying preparation")
                    #endif
                    return renewed
                }
            }
            #if DEBUG
            LoginDiagnostics.record("identity.issued decoding image")
            #endif
            let decodingOptions = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            guard let source = CGImageSourceCreateWithData(result.imageData as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, decodingOptions) else {
                throw PersonalCenterError.invalidImage
            }
            return CampusIdentityCode(image: image, sceneName: result.sceneName,
                                      fetchedAt: result.fetchedAt, expiresAt: result.expiresAt)
        }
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
                let value = try await AppDebug.measure("teaching.request \(Value.self) attempt=\(renewals + 1)") {
                    try await operation(current.client)
                }
                try checkOpen()
                return value
            } catch AuthServerCredentialError.accountFrozen {
                accountFrozen = true
                throw AuthServerCredentialError.accountFrozen
            } catch WUSTLoginClientError.teachingSessionUnavailable {
                // WF already confirmed school SSO: teaching alone is down. Keep the session and
                // let the caller keep its cache; a renewal would only repeat the school check.
                try checkOpen()
                throw WUSTLoginClientError.teachingSessionUnavailable
            } catch where Self.isTeachingSessionRejection(error) {
                try checkOpen()
                #if DEBUG
                LoginDiagnostics.record("teaching rejected replay=\(replay) renewals=\(renewals) \(LoginDiagnostics.failure(error))")
                #endif
                if replay != .readOnly || renewals == 2 || (renewals > 0 && current.renewedWithCredential) {
                    if session?.client === current.client {
                        session = nil
                        // A rejected write cannot be replayed, but the next read can still recover.
                        if renewals > 0 { rememberRecoveryFailure(WUSTLoginClientError.notAuthenticated) }
                    }
                    throw WUSTLoginClientError.notAuthenticated
                }
                current = try await readySession(replacing: current.client, forceCredential: renewals > 0)
                renewals += 1
            }
        }
    }

    func libraryRequest<Value: Sendable>(
        _ query: @Sendable (WUSTLoginClient) async throws -> Value
    ) async throws -> Value {
        try await siteRead(.library) { client in
            do {
                return try await query(client)
            } catch let error as LibraryError {
                await self.rejectLibrarySessionIfNeeded(client, error: error)
                if error == .unexpectedStatusCode(401) { throw LibraryError.authenticationRequired }
                throw error
            }
        }
    }

    private func rejectLibrarySessionIfNeeded(_ client: WUSTLoginClient, error: LibraryError) {
        guard !closed, (sites.client(for: .library) ?? session?.client) === client else { return }
        switch error {
        case .authenticationRequired, .unexpectedStatusCode(401), .ssoFailed(.loginForm),
             .ssoFailed(.missingLibrarySession), .ssoFailed(.statisticsRejected),
             .ssoFailed(.queryRejected), .ssoFailed(.httpStatus(401)):
            sites.invalidate(.library)
            saveServiceCookies([], for: .library)
        default: break
        }
    }

    @ObservationIgnored let learningPreloader = LearningPreloader()
    @ObservationIgnored lazy var chaoxingTasks = ChaoxingTaskStore(cache: cache)
    private(set) var chaoxingReady = false
    private(set) var chaoxingBusy = false
    private(set) var chaoxingFailure: String?
    @ObservationIgnored private var chaoxingPreparation: Task<Void, Never>?

    @ObservationIgnored private let chaoxingRetry = LearningLoginRetry(platform: "chaoxing")

    func setLearningActive(_ active: Bool) {
        chaoxingRetry.setActive(active)
        zhihuishu.loginRetry.setActive(active)
        weLearn.loginRetry.setActive(active)
    }

    // CAS can require a fresh login for the Zhihuishu service even after teaching renewal.
    private func renewZhihuishu(using school: WUSTLoginClient) async throws -> ZhihuishuSchoolSession {
        try checkOpen()
        let id = studentID
        guard !accountFrozen else { throw AuthServerCredentialError.accountFrozen }
        guard let binding = try await preferredSilentBinding() else {
            // Let the shared site reader renew with the configured campus credentials once.
            throw PersonalCenterError.authenticationRequired
        }
        try checkOpen()
        guard pendingVerification == nil else { throw WUSTLoginClientError.operationInProgress }
        LearningLoginRetry.log("zhihuishu", "directPasskey")
        return try await school.prepareZhihuishuSession(binding: binding, applicationName: "FiveEggs") { request in
            try await SchoolPasskey.assertion(request, binding: binding, studentID: id, mode: .silentExperiment)
        }
    }

    private var chaoxingAccess: SchoolLearningAccess {
        SchoolLearningAccess(platform: .chaoxing, studentID: studentID)
    }

    func reloadLearningSync() {
        guard !closed else { return }
        pta.resumeLogin()
        educg.resumeLogin()
        let sync = LearningSync(studentID: studentID)
        guard sync.enabled else { return }
        weLearn.reloadSyncedLogin()
        zhihuishu.reloadSyncedLogin()
        restoreChaoxingIfAvailable()
    }

    private enum ChaoxingAccessMode: String {
        case authorized, snapshotOnly, waitingForSync, revoked, localDisabled
        var canRead: Bool { self == .authorized || self == .snapshotOnly }
    }

    private func chaoxingMode() throws -> ChaoxingAccessMode {
        let access = chaoxingAccess
        let store: LearningSessionStore<[ChaoxingCookie]> = access.sessions()
        if try access.isRevoked() { return .revoked }
        if access.allowsAutomaticLogin { return .authorized }
        guard store.sync.enabled else { return .localDisabled }
        if try store.snapshot()?.contains(where: { $0.restore(at: .now) != nil }) == true {
            return .snapshotOnly
        }
        return .waitingForSync
    }

    private func restoreChaoxingIfAvailable() {
        guard !closed, !chaoxingBusy else { return }
        do {
            let mode = try chaoxingMode()
            if !chaoxingReady { LearningLoginRetry.log("chaoxing", mode.rawValue) }
            switch mode {
            case .authorized, .snapshotOnly:
                if !chaoxingReady { connectChaoxing(manual: false) }
            case .revoked, .waitingForSync, .localDisabled:
                guard chaoxingReady else { return }
                chaoxingReady = false
                chaoxingTasks.cancel()
                sites.invalidate(.chaoxing)
                Task { try? await cache.removeChaoxingTasks() }
            }
        } catch {
            LearningLoginRetry.log("chaoxing", "storageFailed", error: error)
        }
    }

    // Keychain delivery can trail the first foreground event. Probe only for
    // new data, never repeat a failed login for the same authorization.
    func awaitChaoxingSync() async {
        guard !closed, LearningSync(studentID: studentID).enabled else { return }
        var previous = try? chaoxingMode()
        for delay in [2, 5, 15, 30] {
            guard !chaoxingReady, previous != .authorized, previous != .revoked else { return }
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !closed, !Task.isCancelled, !chaoxingReady,
                  LearningSync(studentID: studentID).enabled else { return }
            guard !chaoxingBusy, let incoming = try? chaoxingMode(), incoming != previous else { continue }
            previous = incoming
            restoreChaoxingIfAvailable()
        }
    }

    func prepareLearningSessions() {
        guard !closed else { return }
        zhihuishu.prepareLogin { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.siteRead(.personalCenter) { [weak self] school in
                try Task.checkCancellation()
                do { return try await school.prepareZhihuishuSession() }
                catch WUSTLoginClientError.notAuthenticated {
                    guard let self else { throw CancellationError() }
                    return try await self.renewZhihuishu(using: school)
                }
            }
        }
        weLearn.prepareLogin()
        pta.resumeLogin()
        educg.prepareLogin()
        restoreChaoxingIfAvailable()
    }

    func isLearningSignedIn(_ tool: CampusTool) -> Bool {
        guard !closed else { return false }
        switch tool {
        case .chaoxing: return chaoxingReady
        case .zhihuishu: return zhihuishu.isSignedIn
        case .pta: return pta.connected
        case .educg: return educg.connected
        case .weLearn: return weLearn.client != nil && !weLearn.needsLogin
        default: return false
        }
    }

    func connectChaoxing(manual: Bool) {
        guard !closed, !chaoxingBusy, !chaoxingReady else { return }
        if !manual {
            guard (try? chaoxingMode().canRead) == true else { return }
        }
        chaoxingRetry.cancel()
        LearningLoginRetry.log("chaoxing", manual ? "manual" : "restore")
        chaoxingBusy = true
        chaoxingFailure = nil
        chaoxingPreparation = Task { [self] in
            defer { chaoxingPreparation = nil; chaoxingBusy = false }
            do {
                let connected = try await Self.$isManualRefresh.withValue(manual) { () async throws -> Bool in
                    if manual { retryFailedRecovery() }
                    _ = try await readySession()
                    try checkOpen()
                    let completingVerification = pendingVerification != nil && verificationSite == .chaoxing
                    LearningLoginRetry.log("chaoxing", "campusReady")
                    return try await withChaoxingSession(manual: manual) { current -> Bool in
                        // Completing the site's challenge already followed its SSO callback.
                        guard !completingVerification else { return true }
                        if !manual, try await current.restoreChaoxingCourses() {
                            LearningLoginRetry.log("chaoxing", "snapshotRestored")
                            return true
                        }
                        guard manual || chaoxingAccess.allowsAutomaticLogin else {
                            LearningLoginRetry.log("chaoxing", "snapshotExpiredConsentMissing")
                            return false
                        }
                        LearningLoginRetry.log("chaoxing", "ssoStarted")
                        try await Self.prepareChaoxing(using: current, sites: sites) {
                            try await self.authenticateSite($0)
                        }
                        return true
                    }
                }
                try checkOpen()
                guard connected else { return }
                if manual { try chaoxingAccess.setPermission(true) }
                else { guard try chaoxingMode().canRead else { return } }
                chaoxingReady = true
                LearningLoginRetry.log("chaoxing", "connected")
            } catch {
                guard !closed, !Task.isCancelled else { return }
                chaoxingFailure = campusErrorMessage(error)
                LearningLoginRetry.log("chaoxing", "failed", error: error)
                guard !manual else { return }
                chaoxingRetry.failed(error) { [weak self] in
                    guard let self, !self.closed, (try? self.chaoxingMode().canRead) == true,
                          self.pendingVerification == nil else { return }
                    if let failure = self.lastRecoveryError, LearningLoginRetry.transient(failure.error) {
                        self.retryFailedRecovery()
                    }
                    self.connectChaoxing(manual: false)
                    Task {
                        await self.chaoxingPreparation?.value
                        guard self.chaoxingReady, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
                        _ = try? await self.fetchChaoxingCourseTasks()
                    }
                }
            }
        }
    }

    func disconnectChaoxing() {
        guard !closed, !chaoxingBusy else { return }
        chaoxingRetry.cancel()
        let revoked: Bool
        do { try chaoxingAccess.setPermission(false); revoked = true }
        catch { revoked = false }
        LearningLoginRetry.log("chaoxing", "signOut")
        chaoxingReady = false
        chaoxingBusy = true
        chaoxingFailure = nil
        chaoxingTasks.cancel()
        sites.invalidate(.chaoxing)
        let store: LearningSessionStore<[ChaoxingCookie]> = chaoxingAccess.sessions()
        let removed = store.deleteSnapshot()
        Task {
            defer { chaoxingBusy = false }
            do {
                try await cache.removeChaoxingTasks()
                if !removed || !revoked { throw CocoaError(.fileWriteUnknown) }
            } catch { chaoxingFailure = String(localized: "未能清除全部超星缓存。") }
        }
    }

    func resumeLearningPreloads() {
        guard !closed else { return }
        learningPreloader.resume { [weak self] platform in
            guard let self, !self.closed else { return }
            switch platform {
            case .chaoxing:
                await self.chaoxingPreparation?.value
                guard self.chaoxingReady, !Task.isCancelled, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
                _ = try? await self.fetchChaoxingCourseTasks()
            case .pta: await self.pta.refresh(preload: true)
            case .educg:
                await self.educg.refresh(preload: true)
            case .weLearn:
                await self.weLearn.preload()
            case .zhihuishu:
                await self.zhihuishu.preload()
            }
        }
    }

    func fetchChaoxingCourseTasks() async throws -> ChaoxingTaskStore.Snapshot {
        try checkOpen()
        guard chaoxingReady, try chaoxingMode().canRead else { throw ChaoxingInboxError.loginForm }
        return try await chaoxingTasks.load(force: Self.isManualRefresh) {
            try self.checkOpen()
            guard self.chaoxingReady else { throw CancellationError() }
            do {
                let result = try await self.withChaoxingSession { current in
                    try await self.sites.read(.chaoxing, using: current, authenticate: { destination in
                        guard self.chaoxingAccess.allowsAutomaticLogin else { throw ChaoxingInboxError.loginForm }
                        return try await self.authenticateSite(destination)
                    }) {
                        try await $0.fetchChaoxingCourseTasks()
                    }
                }
                return .init(tasks: result.exams + result.assignments, missing: result.missingLists)
            } catch {
                try self.checkOpen()
                switch error {
                case ChaoxingInboxError.authenticationRequired, ChaoxingInboxError.loginForm, is SecondaryVerificationRequired:
                    self.chaoxingReady = false
                    self.chaoxingFailure = campusErrorMessage(error)
                default: break
                }
                throw error
            }
        }
    }

    // A site renewal signs in at the Chaoxing destination itself. Replaying the
    // SSO entry after that can return a fresh campus login form on a valid session.
    static func prepareChaoxing(
        using current: WUSTLoginClient, sites: SchoolSiteSessions,
        authenticate: @escaping @MainActor @Sendable (SchoolLoginDestination) async throws -> WUSTLoginClient
    ) async throws {
        do {
            try await current.prepareChaoxingSession()
        } catch ChaoxingInboxError.loginForm {
            _ = try await sites.renew(.chaoxing, replacing: current) {
                try await authenticate(.chaoxing)
            }
        }
    }

    private func withChaoxingSession<Value: Sendable>(
        manual: Bool = false,
        _ operation: (WUSTLoginClient) async throws -> Value
    ) async throws -> Value {
        let store: LearningSessionStore<[ChaoxingCookie]> = chaoxingAccess.sessions()
        return try await withSiteClient(.chaoxing) { current in
            let original = try store.snapshot()
            if let saved = original, !saved.isEmpty {
                try? await current.withSchoolSession { transport in
                    guard let jar = transport.configuration.httpCookieStorage,
                          !(jar.cookies ?? []).contains(where: { ChaoxingCookie($0) != nil }) else { return }
                    for entry in saved {
                        if let cookie = entry.restore(at: .now) { jar.setCookie(cookie) }
                    }
                }
                try checkOpen()
            }
            let result = try await operation(current)
            try checkOpen()
            let verified = sites.client(for: .chaoxing) ?? current
            if store.sync.enabled, let cookies = try? await verified.withSchoolSession(perform: { transport in
                (transport.configuration.httpCookieStorage?.cookies ?? []).compactMap(ChaoxingCookie.init)
            }), !cookies.isEmpty {
                try checkOpen()
                if store.sync.enabled, manual || chaoxingAccess.allowsAutomaticLogin,
                   original != cookies, (try? store.snapshot()) == original {
                    try? store.save(cookies)
                }
            }
            return result
        }
    }

    func fetchSecondClassTranscript() async throws -> SecondClassTranscript {
        try await siteRead(.secondClass) { try await $0.fetchSecondClassTranscript() }
    }

    func readNotice<Value: Sendable>(
        at url: URL, _ read: @Sendable (URLSession) async throws -> Value
    ) async throws -> Value {
        let site: SchoolLoginDestination = url.host?.lowercased() == NoticeSource.campus.listURL.host
            ? .campusNotices : .personalCenter
        do {
            return try await siteRead(site) { owner in
                do { return try await owner.withSchoolSession(perform: read) }
                catch WUSTLoginClientError.notAuthenticated, NoticeError.authenticationRequired {
                    throw site.signInRequired
                }
            }
        } catch PersonalCenterError.authenticationRequired {
            throw NoticeError.authenticationRequired
        }
    }

    func fetchShuttleSchedule() async throws -> CampusShuttleSchedule {
        try await siteRead(.campusShuttle) { try await $0.fetchCampusShuttleSchedule() }
    }

    private func authenticateSite(_ destination: SchoolLoginDestination) async throws -> WUSTLoginClient {
        try checkOpen()
        guard !accountFrozen else { throw AuthServerCredentialError.accountFrozen }
        #if DEBUG
        LoginDiagnostics.record("\(destination) renewal started teachingRecovery=\(recovery != nil) pendingVerification=\(pendingVerification != nil)")
        #endif
        // A teaching refresh can start while the initial site request is in flight.
        // Wait for that credential flow, but never install its client for this site.
        if let recovery { _ = try await awaitRecovery(recovery) }
        if let pendingVerification {
            guard verificationSite == destination else { throw WUSTLoginClientError.operationInProgress }
            return try await resolveVerification(pendingVerification).client
        }
        try checkOpen()
        guard !accountFrozen else { throw AuthServerCredentialError.accountFrozen }
        do {
            if destination == .chaoxing, let personal = sites.client(for: .personalCenter) {
                let candidate = try makeCampusLoginClient(username: studentID, site: destination)
                if try await candidate.tryChaoxingSSO(from: personal) {
                    try checkOpen()
                    guard !accountFrozen else { throw AuthServerCredentialError.accountFrozen }
                    return candidate
                }
            }
            let renewed = try await recover(tryCachedTeachingSession: false, forceCredential: true,
                                            destination: destination)
            try checkOpen()
            guard !accountFrozen else { throw AuthServerCredentialError.accountFrozen }
            #if DEBUG
            LoginDiagnostics.record("\(destination) renewal succeeded")
            #endif
            let verifiedID = await renewed.client.verifiedSiteStudentID
            if let snapshot = await cookieSnapshot(using: renewed.client) {
                try checkOpen()
                rememberVerifiedProfile(snapshot, id: verifiedID, site: destination)
            }
            return renewed.client
        } catch AuthServerCredentialError.accountFrozen {
            accountFrozen = true
            throw AuthServerCredentialError.accountFrozen
        } catch let verification as SecondaryVerificationRequired {
            guard Self.isManualRefresh, let pendingVerification, verificationSite == destination else { throw verification }
            return try await resolveVerification(pendingVerification).client
        } catch {
            #if DEBUG
            LoginDiagnostics.record("\(destination) renewal failed \(LoginDiagnostics.failure(error))")
            #endif
            // Only a confirmed login rejection should prompt for site credentials.
            ShuttleDiagnostics.record("\(destination) renewal failed: \(type(of: error))")
            throw Self.siteRenewalError(error, destination: destination)
        }
    }

    static func siteRenewalError(_ error: Error, destination: SchoolLoginDestination) -> Error {
        switch error {
        case WUSTLoginClientError.notAuthenticated, AuthServerCredentialError.invalidCredentials,
             AuthServerLoginError.loginNotCompleted, AuthServerReAuthError.challengeExpired:
            return destination.signInRequired
        default:
            return error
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
             StudentInfoServiceError.authenticationRequired,
             StudentInfoServiceError.unexpectedStatusCode(401),
             TeachingEvaluationError.authenticationRequired,
             TimetableError.authenticationRequired,
             TimetableError.unexpectedStatusCode(401),
             ExamError.authenticationRequired,
             ExamError.unexpectedStatusCode(401),
             GradeError.authenticationRequired,
             GradeError.unexpectedStatusCode(401),
             CreditProgressError.authenticationRequired,
             CreditProgressError.unexpectedStatusCode(401),
             TrainingPlanError.authenticationRequired,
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

    // A rejected session is independent of the periodic refresh schedule.
    // Coalesce bursts without suppressing later attempts for the whole 50 minutes.
    private func rememberRecoveryFailure(_ error: Error) {
        var until = nextRefreshAt
        if case WUSTLoginClientError.notAuthenticated = error {
            until = min(until, .now.addingTimeInterval(30))
        }
        lastRecoveryError = (error, until)
    }

    func checkForegroundSession() async throws {
        if session == nil {
            _ = try await readySession()
            return
        }
        try await request(replay: .readOnly) { current in
            guard (try await current.ensureSession()).isSignedIn else {
                throw WUSTLoginClientError.notAuthenticated
            }
            await updateCookies(using: current)
        }
    }

    func maintainWhileActive() async {
        if nextRefreshAt > .now, !Task.isCancelled, !closed {
            do {
                try await checkForegroundSession()
            } catch {
                #if DEBUG
                LoginDiagnostics.record("foreground check failed \(LoginDiagnostics.failure(error))")
                #endif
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

    func close(preservingZhihuishuConsent: Bool = false, preservingLearningSessions: Bool = false) {
        closed = true
        campusCard.close()
        zhihuishu.close(preservingConsent: preservingZhihuishuConsent, preservingSnapshot: preservingLearningSessions)
        chaoxingRetry.cancel()
        learningPreloader.stop()
        chaoxingTasks.cancel()
        chaoxingPreparation?.cancel()
        weLearn.close()
        pta.close()
        educg.close()
        recovery?.cancel()
        if !preservingLearningSessions, !LearningSync(studentID: studentID).enabled {
            let store: LearningSessionStore<[ChaoxingCookie]> = chaoxingAccess.sessions()
            _ = store.deleteSnapshot()
        }
        personalRestore?.cancel()
        personalRestore = nil
        personalCookies = []
        sites.close()
        if let client = abandonPendingVerificationNow() {
            Task { await client.cancelReAuthLogin() }
        }
        identityCodes.close()
        profile.close()
        cookies = []
        shuttlePortalStore = nil
        try? WUSTAccount.cacheSession([], studentID: studentID, in: context)
        if let client = session?.client { Task { try? await client.logout() } }
        session = nil
    }

    private func readySession(
        refresh: Bool = false,
        replacing rejectedClient: WUSTLoginClient? = nil,
        forceCredential: Bool = false
    ) async throws -> AuthenticatedSession {
        try checkOpen()
        guard !accountFrozen else { throw AuthServerCredentialError.accountFrozen }
        if let pendingVerification, verificationSite == .teaching {
            return try await resolveVerification(pendingVerification)
        }
        let replacingCurrent = rejectedClient != nil && session?.client === rejectedClient
        if let session, !refresh, !replacingCurrent { return session }
        // Do not start a second credential flow over an active site verification.
        if sites.isRenewing || pendingVerification != nil {
            if let session, !replacingCurrent { return session }
            throw WUSTLoginClientError.operationInProgress
        }
        if replacingCurrent {
            session = nil
            lastRecoveryError = nil
        }
        if let recovery { return try await awaitRecovery(recovery) }
        if let failure = lastRecoveryError, failure.until > .now {
            #if DEBUG
            LoginDiagnostics.record("teaching recovery deferred \(LoginDiagnostics.failure(failure.error))")
            #endif
            throw failure.error
        }

        let task = Task {
            defer { recovery = nil }
            nextRefreshAt = .now.addingTimeInterval(Self.refreshInterval)
            do {
                #if DEBUG
                LoginDiagnostics.record("teaching recovery started forceCredential=\(forceCredential)")
                #endif
                let renewed = try await recover(
                    tryCachedTeachingSession: !refresh && rejectedClient == nil,
                    forceCredential: forceCredential, destination: .teaching
                )
                let snapshot = await cookieSnapshot(using: renewed.client)
                try checkOpen()
                if let snapshot { saveCookies(snapshot) }
                session = renewed
                lastRecoveryError = nil
                #if DEBUG
                LoginDiagnostics.record("teaching recovery succeeded credential=\(renewed.renewedWithCredential)")
                #endif
                return renewed
            } catch {
                try checkOpen()
                if case AuthServerCredentialError.accountFrozen = error { accountFrozen = true }
                #if DEBUG
                LoginDiagnostics.record("teaching recovery failed \(LoginDiagnostics.failure(error))")
                #endif
                // A network failure is transient: do not pin it as the reason the session is
                // unavailable, or one dropped connection would block renewal for the whole
                // refresh interval. The next request simply tries again.
                if !Self.isCancellation(error), !(error is SecondaryVerificationRequired),
                   !Self.isNetworkFailure(error) {
                    rememberRecoveryFailure(error)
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
            guard let pendingVerification, verificationSite == .teaching else { throw CancellationError() }
            return try await resolveVerification(pendingVerification)
        }
    }

    private func resolveVerification(_ model: SecondaryVerificationModel) async throws -> AuthenticatedSession {
        try checkOpen()
        guard Self.isManualRefresh else {
            throw SecondaryVerificationRequired(isAutomaticOTPFailure: false,
                                                automaticRecoveryFailure: model.automaticRecoveryFailure)
        }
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
        switch error {
        case AuthServerCredentialError.accountFrozen, AuthServerLoginError.responseFailure(.unexpectedHost),
             AuthServerPasskeyError.invalidRelyingParty, AuthServerPasskeyError.unexpectedRedirect,
             WUSTLoginClientError.studentIDMismatch:
            return true
        default: break
        }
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

    private func preferredSilentBinding() async throws -> AuthServerPasskeyBinding? {
        let prefersOTP = CampusNetworkPreference.silentLogin == .otp
            ? await CampusNetworkPreference.hasConfirmedOTP(studentID: studentID)
            : false
        try checkOpen()
        var silentBinding: AuthServerPasskeyBinding?
        if prefersOTP {
            ShuttleDiagnostics.record("passkey skipped: saved preference selects OTP")
        } else {
            do {
                silentBinding = try SchoolPasskey.silentBinding(studentID: studentID)
                if silentBinding == nil { ShuttleDiagnostics.record("passkey skipped: no silent binding") }
            } catch {
                ShuttleDiagnostics.record("passkey binding read failed: type=\(String(reflecting: type(of: error))), code=\((error as NSError).code)")
            }
        }
        return silentBinding
    }

    private func recover(tryCachedTeachingSession: Bool, forceCredential: Bool, destination: SchoolLoginDestination) async throws -> AuthenticatedSession {
        var cookieFailure: Error = WUSTLoginClientError.notAuthenticated
        if tryCachedTeachingSession, cookies.contains(where: { $0.isTeachingCookie && $0.restore(at: .now) != nil }) {
            do {
                let restored = try await Self.restoreTeachingSession(cookies: cookies, studentID: studentID, exchangeTicket: false)
                return AuthenticatedSession(client: restored, renewedWithCredential: false)
            } catch where Self.isCancellation(error) {
                throw CancellationError()
            } catch {
                // The restore could not even reach the school: keep the session and report the
                // network problem instead of treating it as expired credentials.
                if Self.isNetworkFailure(error) { throw error }
                // A certificate problem must end here; another credential would fail the same way.
                if Self.isSecurityFailure(error) { throw error }
                #if DEBUG
                LoginDiagnostics.record("teaching cookie restore failed \(LoginDiagnostics.failure(error))")
                #endif
                cookieFailure = error
            }
        }
        try checkOpen()
        if !forceCredential, cookies.contains(where: { $0.isSchoolAuthenticationCookie && $0.restore(at: .now) != nil }) {
            do {
                let exchanged = try await Self.restoreTeachingSession(cookies: cookies, studentID: studentID, exchangeTicket: true)
                return AuthenticatedSession(client: exchanged, renewedWithCredential: false)
            } catch where Self.isCancellation(error) {
                throw CancellationError()
            } catch {
                if Self.isNetworkFailure(error) { throw error }
                if Self.isSecurityFailure(error) { throw error }
                #if DEBUG
                LoginDiagnostics.record("teaching SSO exchange failed \(LoginDiagnostics.failure(error))")
                #endif
                cookieFailure = error
            }
        }
        try checkOpen()
        let silentBinding = try await preferredSilentBinding()
        if let binding = silentBinding {
            #if DEBUG
            LoginDiagnostics.record("\(destination) passkey started")
            #endif
            ShuttleDiagnostics.record("passkey authentication started")
            let candidate = try makeCampusLoginClient(username: studentID, site: destination)
            var passkeyAuthenticated = false
            do {
                return try await withTaskCancellationHandler {
                    try await SchoolPasskey.authenticate(binding: binding, studentID: studentID,
                                                         client: candidate, mode: .silentExperiment, destination: destination)
                    passkeyAuthenticated = true
                    ShuttleDiagnostics.record("passkey authentication completed; checking account")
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
                #if DEBUG
                LoginDiagnostics.record("\(destination) passkey failed signedIn=\(passkeyAuthenticated) \(LoginDiagnostics.failure(error))")
                #endif
                ShuttleDiagnostics.record("passkey recovery failed: signedIn=\(passkeyAuthenticated), type=\(String(reflecting: type(of: error))), code=\((error as NSError).code)")
                // The key was accepted: a later teaching check failing does not make the
                // sign-in incomplete, so no second factor is added on top of a valid passkey.
                if !passkeyAuthenticated, let challenge = await candidate.pendingReAuthChallenge {
                    throw try await hold(candidate, destination: destination, challenge: challenge,
                                         isAutomaticOTPFailure: error is WUSTLoginClient.OTPVerificationError)
                }
                try? await candidate.logout()
                if destination != .teaching || passkeyAuthenticated { throw error }
                cookieFailure = error
            }
        }
        try checkOpen()
        guard !savedPasswordRejected else { throw WUSTLoginClientError.notAuthenticated }
        let localPassword = try WUSTAccount.savedPassword(studentID: studentID, in: context)
        let fallback = destination == .chaoxing && localPassword == nil
            ? try LearningSync(studentID: studentID).credential(.chaoxing)?.password : nil
        guard let password = localPassword ?? fallback else {
            if Self.isTeachingSessionRejection(cookieFailure) { throw WUSTLoginClientError.notAuthenticated }
            throw cookieFailure
        }
        #if DEBUG
        LoginDiagnostics.record("\(destination) password authentication started")
        #endif
        ShuttleDiagnostics.record("password authentication started after credential selection")
        let loggedIn = try await loginWithSavedPassword(password, destination: destination)
        return AuthenticatedSession(client: loggedIn, renewedWithCredential: true)
    }

    private func loginWithSavedPassword(_ password: String, destination: SchoolLoginDestination = .teaching) async throws -> WUSTLoginClient {
        let limit = destination == .teaching ? Self.maximumRenewalAttempts : 1
        for attempt in 1...limit {
            try checkOpen()
            let candidate = try makeCampusLoginClient(username: studentID, site: destination)
            do {
                return try await withTaskCancellationHandler {
                    guard (try await candidate.loginWithAuthServer(password: password, maxSliderAttempts: 1, destination: destination)).isSignedIn else {
                        throw AuthServerLoginError.loginNotCompleted
                    }
                    try await CampusAuthentication.checkTeachingAccountIfAvailable(using: candidate, studentID: studentID)
                    return candidate
                } onCancel: {
                    Task { try? await candidate.logout() }
                }
            } catch AuthServerCredentialError.invalidCredentials {
                savedPasswordRejected = true
                #if DEBUG
                LoginDiagnostics.record("\(destination) saved password rejected")
                #endif
                throw WUSTLoginClientError.notAuthenticated
            } catch WUSTLoginClientError.studentIDMismatch {
                savedPasswordRejected = true
                #if DEBUG
                LoginDiagnostics.record("\(destination) account mismatch after password login")
                #endif
                throw WUSTLoginClientError.notAuthenticated
            } catch where Self.isCancellation(error) {
                throw CancellationError()
            } catch {
                if Self.isNetworkFailure(error) || Self.isSecurityFailure(error) { throw error }
                if let challenge = await candidate.pendingReAuthChallenge {
                    throw try await hold(
                        candidate, destination: destination, challenge: challenge,
                        isAutomaticOTPFailure: error is WUSTLoginClient.OTPVerificationError
                    )
                }
                switch error as? SliderCaptchaError {
                case .noReliableMatch, .rejected, .challengeRefreshLimitExceeded:
                    guard attempt < limit else { throw error }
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
        _ client: WUSTLoginClient, destination: SchoolLoginDestination, challenge: AuthServerReAuthChallenge, isAutomaticOTPFailure: Bool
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
        let failure = await client.automaticReAuthFailure
        try checkOpen()
        model.automaticRecoveryFailure = failure
        let methods = challenge.availableMethods.map(\.rawValue).joined(separator: ",")
        ShuttleDiagnostics.record("reauth methods=\(methods), active=\(challenge.currentMethod.rawValue)")
        if let failure {
            ShuttleDiagnostics.record("automatic reauth stopped: stage=\(failure.stage.rawValue), type=\(failure.errorType ?? "-"), code=\(failure.errorCode.map(String.init) ?? "-"), reason=\(failure.localizedDescription)")
        } else {
            ShuttleDiagnostics.record("automatic reauth stopped without OTP failure metadata")
        }
        verificationSite = destination
        pendingVerification = model
        // A human step is in progress, not an error to remember: never let a stale
        // `SecondaryVerificationRequired` block later retries.
        if destination == .teaching { lastRecoveryError = nil }
        return SecondaryVerificationRequired(isAutomaticOTPFailure: isAutomaticOTPFailure, automaticRecoveryFailure: failure)
    }

    /// Suspends until the human completes, cancels or the session closes. Resumes with the
    /// authenticated client so the original request continues on the same cookies.
    private func waitForVerification(_ model: SecondaryVerificationModel) async throws -> AuthenticatedSession {
        try checkOpen()
        guard pendingVerification === model else { throw SecondaryVerificationRequired(isAutomaticOTPFailure: false) }
        nextRefreshAt = .now.addingTimeInterval(Self.refreshInterval)
        return try await verificationWaiters.wait { pendingVerification === model && !closed }
    }

    /// Ignore callbacks from a challenge that has already been replaced.
    func resumePendingVerification(id: UUID) async {
        guard let model = pendingVerification, model.id == id, !closed else { return }
        // The generation stays "pending" until the snapshot is read, so no request starts a new
        // login in between and `abandon` can still find this model.
        do {
            try await CampusAuthentication.checkTeachingAccountIfAvailable(using: model.client, studentID: studentID)
            let snapshot = await cookieSnapshot(using: model.client)
            let verifiedID = await model.client.verifiedSiteStudentID
            try checkOpen()
            guard pendingVerification === model, model.id == id else { return }
            let renewed = AuthenticatedSession(client: model.client, renewedWithCredential: true)
            guard !accountFrozen else { throw AuthServerCredentialError.accountFrozen }
            if verificationSite == .teaching {
                if let snapshot { saveCookies(snapshot) }
                session = renewed
                lastRecoveryError = nil
            } else {
                try sites.install(model.client, for: verificationSite)
                if let snapshot { rememberVerifiedProfile(snapshot, id: verifiedID, site: verificationSite) }
            }
            pendingVerification = nil
            verificationWaiters.finish(.success(renewed))
        } catch {
            guard pendingVerification === model else { return }
            pendingVerification = nil
            if case AuthServerCredentialError.accountFrozen = error { accountFrozen = true }
            verificationWaiters.finish(.failure(error))
        }
    }

    /// Cancelled in the sheet, or the session is closing (sign-out / account switch). The model
    /// is marked terminal and the *same* client discards the challenge, so an in-flight request
    /// can neither continue nor persist a token, and a late result cannot revive the session.
    func abandonPendingVerification(id: UUID? = nil) async {
        guard let model = pendingVerification else {
            // Nothing pending: make sure no stale waiter lingers from an earlier challenge.
            verificationWaiters.cancelAll()
            return
        }
        if let id, model.id != id { return }
        // Detach first so no new waiter attaches while the client is being told to cancel.
        pendingVerification = nil
        verificationWaiters.cancelAll()
        await model.terminate()
    }

    /// Synchronous part for `close()`: detaches the model, marks it terminal and fails the
    /// waiters. Returns the client that must still be told to cancel (done by `close()`).
    @discardableResult
    private func abandonPendingVerificationNow() -> WUSTLoginClient? {
        guard let model = pendingVerification else {
            verificationWaiters.cancelAll()
            return nil
        }
        pendingVerification = nil
        verificationWaiters.cancelAll()
        // Mark terminal synchronously (cancels in-flight model task); the client cancel follows.
        model.terminateNow()
        return model.client
    }

    /// SMS sign-in may start with a phone number. Only after fetching the real
    /// profile can WF import that session under the verified student ID.
    static func bindSMSClient(
        _ client: WUSTLoginClient, studentID: String,
        makeClient: (String) throws -> WUSTLoginClient = { try makeCampusLoginClient(username: $0) }
    ) async throws -> WUSTLoginClient {
        let snapshot = try await client.withSchoolSession { session in
            (session.configuration.httpCookieStorage?.cookies ?? []).compactMap(CampusCookie.init)
        }
        return try await Self.restoreTeachingSession(cookies: snapshot, studentID: studentID, exchangeTicket: false,
                                                    makeClient: makeClient)
    }

    private func cookieSnapshot(using client: WUSTLoginClient) async -> [CampusCookie]? {
        try? await client.withSchoolSession { session in
            (session.configuration.httpCookieStorage?.cookies ?? []).compactMap(CampusCookie.init)
        }
    }

    /// A remounted error row, dismissal or failed verification must not reopen the sheet.
    func offerLibraryLoginOnce() -> Bool {
        guard !closed, !accountFrozen, !offeredLibraryLogin else { return false }
        offeredLibraryLogin = true
        return true
    }

    /// Keep a reader login separate from the app's primary school session. Only publish
    /// it after the same browser has confirmed the account and the library returned stats.
    func completeLibraryLogin(in view: WKWebView) async throws {
        try checkOpen()
        guard !accountFrozen else { throw AuthServerCredentialError.accountFrozen }
        let candidate = try makeCampusLoginClient(username: studentID)
        _ = try await UndergraduateWebLogin.complete(in: view, using: candidate)
        _ = try await CampusAuthentication.fetchVerifiedStudentInfo(using: candidate, studentID: studentID)
        try checkOpen()
        do {
            _ = try await candidate.ensureLibrarySession()
        } catch AuthServerCredentialError.accountFrozen {
            accountFrozen = true
            throw AuthServerCredentialError.accountFrozen
        }
        try checkOpen()
        guard !accountFrozen else { throw AuthServerCredentialError.accountFrozen }
        try sites.install(candidate, for: .library)
        await updateService(.library, using: candidate)
        try checkOpen()
    }

    // A fresh login owns the matching CAS cookie and User-Agent. Exchange the
    // ticket before a legacy service redirect can clear that cookie. Never
    // overwrite the resulting session with an older saved service cookie.
    private func restoreServiceIfNeeded(_ site: SchoolLoginDestination, using current: WUSTLoginClient) async throws {
        guard sites.client(for: site) == nil else { return }
        if try await current.prepareSchoolService(site) {
            try checkOpen()
            return
        }
        let saved = cookies.filter { $0.serviceSite == site && $0.restore(at: .now) != nil }
        if saved.isEmpty {
            let school = personalCookies.filter(\.isSchoolAuthenticationCookie).compactMap { $0.restore(at: .now) }
            guard school.contains(where: { $0.name == "CASTGC" && !$0.value.isEmpty }) else { return }
            let candidate = try makeCampusLoginClient(username: studentID, site: site)
            guard try await candidate.restorePersonalCenterSession(school) else { return }
            try checkOpen()
            guard !accountFrozen else { throw AuthServerCredentialError.accountFrozen }
            if sites.client(for: site) == nil { try sites.install(candidate, for: site) }
            return
        }
        guard session?.client === current else { return }
        try await current.withSchoolSession { session in
            guard let store = session.configuration.httpCookieStorage else { return }
            let present = (store.cookies ?? []).compactMap(CampusCookie.init)
            for entry in saved where !present.contains(where: {
                $0.domain == entry.domain && $0.name == entry.name && $0.path == entry.path
            }) {
                if let cookie = entry.restore(at: .now) { store.setCookie(cookie) }
            }
        }
        try checkOpen()
        guard sites.client(for: site) != nil || session?.client === current else { throw CancellationError() }
    }

    // Avatar, nickname and identity code may all start before the first profile GET returns.
    private func restorePersonalCenterIfNeeded() async throws {
        if let personalRestore { return try await personalRestore.value }
        guard sites.client(for: .personalCenter) == nil, !personalCookies.isEmpty else { return }
        let original = personalCookies
        let saved = personalCookies.filter(\.isSchoolAuthenticationCookie).compactMap { $0.restore(at: .now) }
        guard !saved.isEmpty else { savePersonalCookies([]); return }
        let task = Task { @MainActor [self] in
            defer { personalRestore = nil }
            let candidate = try makeCampusLoginClient(username: studentID, site: .personalCenter)
            let accepted: Bool
            do {
                accepted = try await candidate.restorePersonalCenterSession(saved)
            } catch WUSTLoginClientError.studentIDMismatch {
                try checkOpen()
                if personalCookies == original { savePersonalCookies([]) }
                throw WUSTLoginClientError.studentIDMismatch
            }
            try checkOpen()
            guard !accountFrozen, sites.client(for: .personalCenter) == nil, personalCookies == original else { return }
            guard accepted else { savePersonalCookies([]); return }
            try sites.install(candidate, for: .personalCenter)
            await updatePersonalCookies(using: candidate)
        }
        personalRestore = task
        try await task.value
    }

    // A new CAS login can retire the previous personal session. Only a profile
    // verified by WF for this account may replace it, never a service cookie alone.
    private func rememberVerifiedProfile(_ snapshot: [CampusCookie], id: String?, site: SchoolLoginDestination) {
        if site != .personalCenter {
            guard id == studentID, Self.usesServiceTicket(site),
                  snapshot.contains(where: \.isSchoolAuthenticationCookie) else { return }
            sites.invalidate(.personalCenter)
        }
        savePersonalCookies(snapshot)
    }

    private func updatePersonalCookies(using client: WUSTLoginClient) async {
        guard let snapshot = await cookieSnapshot(using: client), !closed,
              sites.client(for: .personalCenter) === client else { return }
        savePersonalCookies(snapshot)
    }

    private func savePersonalCookies(_ snapshot: [CampusCookie]) {
        let saved = snapshot.filter { $0.isSchoolAuthenticationCookie && $0.restore(at: .now) != nil }
        persistCookies(cookies, personal: saved)
    }

    private func updateService(_ site: SchoolLoginDestination, using client: WUSTLoginClient) async {
        guard let snapshot = await cookieSnapshot(using: client), !closed,
              (sites.client(for: site) ?? session?.client) === client else { return }
        saveServiceCookies(snapshot, for: site)
    }

    private func saveServiceCookies(_ snapshot: [CampusCookie], for site: SchoolLoginDestination) {
        let saved = snapshot.filter { $0.serviceSite == site && $0.restore(at: .now) != nil }
        persistCookies(cookies.filter { $0.serviceSite != site } + saved)
    }

    func shuttlePortalDataStore() async -> WKWebsiteDataStore? {
        guard !closed, !Task.isCancelled else { return nil }
        if let shuttlePortalStore { return shuttlePortalStore }
        guard let store = await schoolLoginDataStore() else { return nil }
        if let shuttlePortalStore { return shuttlePortalStore }
        shuttlePortalStore = store
        return store
    }

    /// Fresh per presentation. Only the current account's school SSO state is shared.
    func schoolLoginDataStore() async -> WKWebsiteDataStore? {
        guard !closed, !Task.isCancelled else { return nil }
        let current = session?.client
        let snapshot: [CampusCookie]?
        if let current {
            snapshot = await cookieSnapshot(using: current)
        } else {
            snapshot = nil
        }
        guard !closed, !Task.isCancelled else { return nil }

        let source = session?.client === current ? (snapshot ?? cookies) : cookies
        let store = WKWebsiteDataStore.nonPersistent()
        for cookie in source.filter(\.isSchoolAuthenticationCookie).compactMap({ $0.restore(at: .now) }) {
            await store.httpCookieStore.setCookie(cookie)
            guard !closed, !Task.isCancelled else { return nil }
        }
        return store
    }

    private func updateCookies(using client: WUSTLoginClient) async {
        guard let snapshot = await cookieSnapshot(using: client),
              !closed, session?.client === client else { return }
        saveCookies(snapshot)
    }

    private func saveCookies(_ snapshot: [CampusCookie]) {
        // Only successful service reads may replace their own cookies.
        persistCookies(snapshot.filter { $0.serviceSite == nil } + cookies.filter { $0.serviceSite != nil })
    }

    private func persistCookies(_ snapshot: [CampusCookie], personal: [CampusCookie]? = nil) {
        let personal = personal ?? personalCookies
        guard !closed, snapshot != cookies || personal != personalCookies else { return }
        do {
            try WUSTAccount.cacheSession(snapshot, personal: personal, studentID: studentID, in: context)
            cookies = snapshot
            personalCookies = personal
        } catch {
            // Retry saving on the next foreground session check.
        }
    }

    /// Rebind only account-scoped cookies. The WF client keeps school-only access
    /// separate from teaching access until it can validate a teaching session.
    static func restoreTeachingSession(
        cookies: [CampusCookie], studentID: String, exchangeTicket: Bool,
        makeClient: (String) throws -> WUSTLoginClient = { try makeCampusLoginClient(username: $0) }
    ) async throws -> WUSTLoginClient {
        try Task.checkCancellation()
        let now = Date.now
        let teaching = exchangeTicket ? [] : cookies.filter(\.isTeachingCookie).compactMap { $0.restore(at: now) }
        let school = cookies.filter(\.isSchoolAuthenticationCookie).compactMap { $0.restore(at: now) }
        let usable = teaching + school
        guard !usable.isEmpty else { throw WUSTLoginClientError.notAuthenticated }

        let client = try makeClient(studentID)
        do {
            let result: WUSTLoginResult
            if teaching.isEmpty {
                result = try await client.exchangeSchoolCookiesForTeachingSession(usable)
            } else {
                result = try await client.adoptUndergraduateWebSession(usable)
            }
            try Task.checkCancellation()
            guard result.isSignedIn else { throw WUSTLoginClientError.notAuthenticated }
            try await CampusAuthentication.checkTeachingAccountIfAvailable(using: client, studentID: studentID)
            try Task.checkCancellation()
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
}
