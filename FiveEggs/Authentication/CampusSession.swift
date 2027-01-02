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
        (try? await CampusOTPSecretStore.isConfigured(for: studentID)) == true
    }
}

/// Resolve the setting at the time of access so an existing login client cannot
/// move an OTP secret back to the previous keychain scope after a settings change.
nonisolated struct CampusOTPSecretStore: OTPSecretStore {
    // Serialize preference changes with reads because WF can migrate a record on load.
    private static let lock = NSLock()

    // Local settings should not initialize a network client or an IPv4 listener.
    @concurrent static func isConfigured(for account: String) async throws -> Bool {
        try Task.checkCancellation()
        guard !account.isEmpty else { throw WUSTLoginClientError.invalidConfiguration }
        return try Self().load(account: account, host: WUSTLoginClient.otpHost) != nil
    }

    @concurrent static func deleteConfirmedToken(for account: String) async throws {
        try Task.checkCancellation()
        guard !account.isEmpty else { throw WUSTLoginClientError.invalidConfiguration }
        try Self().delete(account: account, host: WUSTLoginClient.otpHost)
    }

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

nonisolated func makeCampusLoginClient(username: String, site: SchoolLoginDestination = .teaching,
                                       requireMatchingStudentID: Bool = true) throws -> WUSTLoginClient {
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
            // Paths can include identifiers even when the query string is removed.
            let line = "\(event.stage.rawValue) HTTP \(status) host=\(event.host ?? "-") redirect=\(event.redirectHost ?? "-")"
            logger.notice("[WUSTSession] \(line, privacy: .public)")
            Task { @MainActor in ShuttleDiagnostics.record(line) }
        }
        switch event.stage {
        case .receivedCookies, .copiedCookies, .cookieReadBeforeValidation, .sessionCheckResponse, .studentInfoResponse:
            let scopeCount = event.storedCookieScopes.count
            let line = "session \(event.stage.rawValue) HTTP \(event.statusCode ?? 0) \(event.host ?? "-") scopeCount=\(scopeCount)"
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
                "\(scope.domain) (secure=\(scope.secure), expired=\(scope.expired), permitted=\(scope.domainPermittedForStudentInfo), applies=\(scope.appliesToStudentInfo))"
            }.joined(separator: ", ")
        }

        let fields = [
            "stage=\(event.stage.rawValue)",
            "status=\(event.statusCode.map(String.init) ?? "-")",
            "host=\(event.host ?? "-")",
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
            "scriptNavigation=\(event.containsScriptNavigation.map(String.init) ?? "-")",
            "scriptHost=\(event.scriptNavigationHost ?? "-")",
        ]
        logger.debug("[WUSTSession] \(fields.joined(separator: " "), privacy: .public)")
        #endif
    }
    return try WUSTLoginClient(username: username, allowsIPv6: allowsIPv6, reuseTeachingReads: true,
                               requireMatchingStudentID: requireMatchingStudentID, verifySiteLoginWithProfile: verifyProfile,
                               otpSecretStore: CampusOTPSecretStore(),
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
        if let failure = error as? WUSTFailure {
            return "\(failure.code.rawValue) stage=\(failure.stage) diagnostic=\(failure.diagnosticID)"
        }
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
    @TaskLocal static var isReconnectRead = false
    private(set) var toolReconnectID = 0
    @ObservationIgnored private var waitingForNetwork = false
    private static let refreshInterval: TimeInterval = 50 * 60

    private struct AuthenticatedSession {
        let client: WUSTLoginClient
        var credentialSite: SchoolLoginDestination?
        var renewedWithCredential: Bool { credentialSite != nil }
    }

    @ObservationIgnored let cache: CampusCache
    private struct NoticeKey: Hashable {
        let source: NoticeSource
        let page: URL?
    }
    @ObservationIgnored private let noticePages = SharedCampusRead<NoticeKey, NoticePage>()
    @ObservationIgnored private let gradeOptions = SharedCampusRead<Bool, GradeQueryOptions>()
    @ObservationIgnored private let credits = SharedCampusRead<Bool, CreditProgress>()
    @ObservationIgnored private let libraryStatistics = SharedCampusRead<Bool, LibraryStatistics>()
    @ObservationIgnored private let examOptions = SharedCampusRead<Bool, ExamQueryOptions>()
    @ObservationIgnored private let examSchedules = SharedCampusRead<ExamQuery, ExamSchedule>()
    @ObservationIgnored private let gradeReports = SharedCampusRead<GradeQuery, GradeReport>()
    @ObservationIgnored private let loanPages = SharedCampusRead<Int, LibraryPage<LibraryLoan>>()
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
    @ObservationIgnored private let matchesInitialAccount: Bool
    @ObservationIgnored private let makeClient: (String, SchoolLoginDestination) throws -> WUSTLoginClient
    @ObservationIgnored private var savedSession: WUSTAccount.SessionSnapshot
    @ObservationIgnored private var needsSnapshotRead: Bool
    private var cookies: [CampusCookie] { savedSession.campus }
    private var personalCookies: [CampusCookie] { savedSession.personal }
    @ObservationIgnored private var personalRestore: Task<Void, Error>?
    @ObservationIgnored private var shuttlePortalStore: WKWebsiteDataStore?
    @ObservationIgnored private var recovery: Task<AuthenticatedSession, Error>?
    /// A login whose password was accepted but the school demands a second factor. The client
    /// keeps its cookies and the challenge; `verificationWaiters` resume once it completes.
    private(set) var pendingVerification: SecondaryVerificationModel?
    private var requestedVerificationID: UUID?
    @ObservationIgnored private var settingsVerificationID: UUID?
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
    private let silentLoginCooldown: SilentLoginCooldown
    @ObservationIgnored private var accountFrozen = false {
        didSet { if accountFrozen && !oldValue { silentLoginCooldown.pause() } }
    }
    // A new campus login creates a new session. Until then, never resubmit a
    // rejected password, even when a manual refresh clears the recovery delay.
    @ObservationIgnored private var savedPasswordRejected = false
    @ObservationIgnored private let sites: SchoolSiteSessions
    @ObservationIgnored private var offeredLibraryLogin = false
    @ObservationIgnored private var verificationSite: SchoolLoginDestination = .teaching
    @ObservationIgnored private var closed = false

    init(studentID: String, context: ModelContext, client: WUSTLoginClient? = nil,
         recoveryDefaults: UserDefaults = .standard,
         makeClient: @escaping (String, SchoolLoginDestination) throws -> WUSTLoginClient = {
             try makeCampusLoginClient(username: $0, site: $1)
         }) {
        self.studentID = studentID
        silentLoginCooldown = SilentLoginCooldown(studentID: studentID, defaults: recoveryDefaults)
        self.makeClient = { id, site in
            let candidate = try makeClient(id, site)
            guard candidate.belongs(to: id) else { throw WUSTLoginClientError.studentIDMismatch }
            return candidate
        }
        matchesInitialAccount = client?.belongs(to: studentID) ?? true
        let client = matchesInitialAccount ? client : nil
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
        session = client.map { AuthenticatedSession(client: $0) }
        let cached = try? WUSTAccount.sessionSnapshot(studentID: studentID, in: context)
        needsSnapshotRead = client == nil && cached == nil
        savedSession = cached ?? .init()
        #if DEBUG
        do {
            let mode = try SchoolPasskey.mode(studentID: studentID)
            ShuttleDiagnostics.record("credential preference=\(CampusNetworkPreference.silentLogin.rawValue), passkeyMode=\(mode?.rawValue ?? "missing")")
        } catch {
            ShuttleDiagnostics.record("passkey binding read failed: type=\(String(reflecting: type(of: error))), code=\((error as NSError).code)")
        }
        #endif
    }

    // A locked Keychain is not proof of a missing session. Retry the read before any login.
    private func restoreSnapshotIfNeeded() throws {
        guard needsSnapshotRead else { return }
        savedSession = try WUSTAccount.sessionSnapshot(studentID: studentID, in: context)
        needsSnapshotRead = false
    }

    private static func usesServiceCookies(_ site: SchoolLoginDestination) -> Bool {
        site == .secondClass || site == .campusShuttle || site == .library
    }

    private func withSiteClient<Value: Sendable>(
        _ site: SchoolLoginDestination,
        perform body: (WUSTLoginClient) async throws -> Value
    ) async throws -> Value {
        try checkOpen()
        guard !accountFrozen else { throw AuthServerCredentialError.accountFrozen }
        try restoreSnapshotIfNeeded()
        if site == .personalCenter, pendingVerification == nil {
            try await restorePersonalCenterIfNeeded()
            try checkOpen()
            guard !accountFrozen else { throw AuthServerCredentialError.accountFrozen }
        }
        let current: WUSTLoginClient
        if let client = sites.client(for: site) {
            current = client
        } else if Self.usesServiceCookies(site), session == nil, recovery == nil,
                  cookies.contains(where: { $0.serviceSite == site && $0.restore(at: .now) != nil }) {
            // A valid service session can outlive teaching and CAS. On cold start, let
            // its own endpoint confirm the saved cookies before requesting school access.
            let candidate = try makeClient(studentID, site)
            let saved = cookies.filter { $0.serviceSite == site }.compactMap { $0.restore(at: .now) }
            guard try await candidate.restoreServiceCookies(saved, for: site) else { throw site.signInRequired }
            try checkOpen()
            if sites.client(for: site) == nil { try sites.install(candidate, for: site) }
            current = sites.client(for: site) ?? candidate
        } else if let pendingVerification {
            // The challenge belongs to the account. All manual callers wait for
            // the same result and then obtain their own site's ticket if needed.
            current = try await resolveVerification(pendingVerification).client
        } else if let recovery {
            current = try await awaitRecovery(recovery).client
        } else if let client = session?.client {
            current = client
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
                sites.confirm(site, using: owner)
                await updatePersonalCookies(using: owner)
            }
            try checkOpen()
            return value
        } catch let failure as WUSTFailure where failure.code == .codeRequired {
            try checkOpen()
            guard let pendingVerification else { throw failure }
            throw SecondaryVerificationRequired(isAutomaticOTPFailure: pendingVerification.automaticRecoveryFailure?.stage == .rejected,
                                                automaticRecoveryFailure: pendingVerification.automaticRecoveryFailure)
        } catch where WUSTOperation.login.failure(for: error).code == .accountMismatch {
            try checkOpen()
            await discardMismatchedSession(sites.client(for: site) ?? current)
            throw WUSTLoginClientError.studentIDMismatch
        } catch where WUSTOperation.login.failure(for: error).code == .frozen {
            accountFrozen = true
            throw AuthServerCredentialError.accountFrozen
        }
    }

    private func siteRead<Value: Sendable>(
        _ site: SchoolLoginDestination,
        _ query: @Sendable (WUSTLoginClient) async throws -> Value
    ) async throws -> Value {
        try await withSiteClient(site) { current in
            let scoped = Self.usesServiceCookies(site)
            let attempted = scoped ? try await restoreServiceIfNeeded(site, using: current) : nil
            return try await sites.read(site, using: current, authenticate: {
                try await self.authenticateSite($0, attemptedTicketOn: attempted)
            }) { owner in
                let result = try await query(owner)
                // A manual sign-in can replace the reader while the request is in flight.
                if scoped { await self.updateService(site, using: owner) }
                await self.sites.confirm(site, using: owner)
                return result
            }
        }
    }

    // The timetable and tools only need local data. Read the photo with the nickname on the profile tab.
    func refreshDisplayProfile() async throws -> StudentAvatar? {
        let display = try await siteRead(.personalCenter) { client in
            try await client.fetchStudentDisplayProfile()
        }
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
                do {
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
                } catch let failure as PersonalCenterError {
                    throw WUSTOperation.identityCode.failure(for: failure)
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
        // A confirmation must not recover a session or submit credentials.
        case existingOnly
    }

    func request<Value>(
        replay: ReplayPolicy = .never, _ operation: (WUSTLoginClient) async throws -> Value
    ) async throws -> Value {
        var current: AuthenticatedSession
        if replay == .existingOnly {
            try checkOpen()
            guard !accountFrozen else { throw AuthServerCredentialError.accountFrozen }
            guard let session else { throw WUSTLoginClientError.notAuthenticated }
            current = session
        } else {
            current = try await readySession()
        }
        var renewals = 0
        while true {
            try checkOpen()
            do {
                let value = try await AppDebug.measure("teaching.request \(Value.self) attempt=\(renewals + 1)") {
                    try await operation(current.client)
                }
                try checkOpen()
                if replay == .existingOnly, session?.client !== current.client { throw CancellationError() }
                return value
            } catch where WUSTOperation.login.failure(for: error).code == .accountMismatch {
                try checkOpen()
                await discardMismatchedSession(current.client)
                throw WUSTLoginClientError.studentIDMismatch
            } catch where WUSTOperation.login.failure(for: error).code == .frozen {
                accountFrozen = true
                throw AuthServerCredentialError.accountFrozen
            } catch where WUSTOperation.login.failure(for: error).code == .teachingUnavailable {
                // WF already confirmed school SSO: teaching alone is down. Keep the session and
                // let the caller keep its cache; a renewal would only repeat the school check.
                try checkOpen()
                throw WUSTLoginClientError.teachingSessionUnavailable
            } catch where Self.isTeachingSessionRejection(error) {
                try checkOpen()
                #if DEBUG
                LoginDiagnostics.record("teaching rejected replay=\(replay) renewals=\(renewals) \(LoginDiagnostics.failure(error))")
                #endif
                // Only an idempotent read may be replayed, once. A second rejection
                // is a business error, never permission to force a credential login.
                guard replay == .readOnly, renewals == 0, !current.renewedWithCredential else {
                    throw WUSTLoginClientError.notAuthenticated
                }
                current = try await readySession(replacing: current.client)
                renewals += 1
            }
        }
    }

    func readGradeOptions() async throws -> GradeQueryOptions {
        try await gradeOptions.load(true, generation: await cache.state().generation) {
            try await self.request(replay: .readOnly) { try await $0.fetchGradeQueryOptions() }
        }
    }

    func readCredits() async throws -> CreditProgress {
        try await credits.load(true, generation: await cache.state().generation) {
            try await self.request(replay: .readOnly) { client in
                try await WUSTOperation.credits.perform(diagnostics: CreditRefreshIssue.record) {
                    try await client.fetchCreditProgress()
                }
            }
        }
    }

    func readLibraryStatistics() async throws -> LibraryStatistics {
        try await libraryStatistics.load(true, generation: await cache.state().generation) {
            try await self.libraryRequest { try await $0.ensureLibrarySession() }
        }
    }

    func readExamOptions() async throws -> ExamQueryOptions {
        try await examOptions.load(true, generation: await cache.state().generation) {
            try await self.request(replay: .readOnly) { try await $0.fetchExamQueryOptions() }
        }
    }

    func readExamSchedule(_ query: ExamQuery) async throws -> ExamSchedule {
        try await academicRead(examSchedules, key: "exams.schedule", query: query, hasRows: {
            try AcademicResult.hasExams($0, for: query)
        }) { try await $0.fetchExamSchedule(query: query) }
    }

    func readGrades(_ query: GradeQuery) async throws -> GradeReport {
        try await academicRead(gradeReports, key: "grades.results", query: query, hasRows: {
            try AcademicResult.hasGrades($0, for: query)
        }) { try await $0.fetchGrades(query: query) }
    }

    private func academicRead<Query: Hashable & Encodable & Sendable, Value: Codable & Sendable>(
        _ reads: SharedCampusRead<Query, Value>, key: String, query: Query,
        hasRows: @escaping (Value) throws -> Bool,
        fetch: @escaping (WUSTLoginClient) async throws -> Value
    ) async throws -> Value {
        let generation = await cache.state().generation
        return try await reads.load(query, generation: generation) { [self] in
            try await AcademicResult.confirm(hasRows: hasRows, previouslyPopulated: {
                guard let old = await self.cache.read(Value.self, key: key, query: query) else { return false }
                return try hasRows(old)
            }) { confirming in
                guard await self.cache.state().generation == generation else { throw CancellationError() }
                let value = try await self.request(replay: confirming ? .existingOnly : .readOnly, fetch)
                guard await self.cache.state().generation == generation else { throw CancellationError() }
                return value
            }
        }
    }

    func currentLoans(page: Int) async throws -> LibraryPage<LibraryLoan> {
        let generation = await cache.state().generation
        return try await loanPages.load(page, generation: generation) {
            let (owner, first) = try await self.libraryRequest { client in
                (client, try await client.fetchLibraryCurrentLoans(page: page, pageSize: 20))
            }
            // Confirmation must not open a second account recovery path.
            @MainActor func validateOwner() async throws {
                guard await self.cache.state().generation == generation, !self.accountFrozen,
                      (self.sites.client(for: .library) ?? self.session?.client) === owner
                else { throw CancellationError() }
                try self.checkOpen()
            }
            let result = try await AcademicResult.confirmedLoans(page: page, previouslyPopulated: {
                let saved = await self.cache.read(LibraryPage<LibraryLoan>.self, key: "library.loans",
                                                  query: LibraryPageQuery(page: page))
                return saved?.items.isEmpty == false
            }, read: { confirming in
                guard confirming else { return first }
                try await validateOwner()
                return try await owner.fetchLibraryCurrentLoans(page: page, pageSize: 20)
            }, count: {
                try await validateOwner()
                return try await owner.fetchLibraryStatistics().loanCount
            })
            try await validateOwner()
            return result
        }
    }

    func libraryRequest<Value: Sendable>(
        _ query: @Sendable (WUSTLoginClient) async throws -> Value
    ) async throws -> Value {
        try await siteRead(.library) { client in
            do {
                return try await query(client)
            } catch let failure as WUSTFailure where failure.service == .library && [.siteLogin, .expired, .unauthorized].contains(failure.code) {
                await self.rejectLibrarySessionIfNeeded(client, error: .authenticationRequired)
                throw failure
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

    @ObservationIgnored private var learningPrepared = false
    @ObservationIgnored private var allowsPrefetch = false {
        didSet {
            guard oldValue != allowsPrefetch else { return }
            chaoxingRetry.setPathAllowed(allowsPrefetch)
            zhihuishu.loginRetry.setPathAllowed(allowsPrefetch)
            weLearn.loginRetry.setPathAllowed(allowsPrefetch)
        }
    }

    func prepareLearningSessions() {
        guard !closed else { return }
        if learningPrepared {
            reloadLearningSync()
            resumeLearningPreloads()
            return
        }
        learningPrepared = true
        zhihuishu.prepareLogin { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.siteRead(.personalCenter) { school in
                try Task.checkCancellation()
                do { return try await school.prepareZhihuishuSession() }
                catch where WUSTOperation.login.failure(for: error).code == .expired {
                    // Join the same account recovery as the profile and identity code.
                    throw PersonalCenterError.authenticationRequired
                }
            }
        }
        weLearn.prepareLogin()
        pta.resumeLogin()
        educg.prepareLogin()
        restoreChaoxingIfAvailable()
        resumeLearningPreloads()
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

    func pauseLearningPreloads() {
        allowsPrefetch = false
        learningPreloader.pause()
    }

    func updatePreloadPath(connected: Bool, constrained: Bool, weakLink: Bool) {
        allowsPrefetch = LearningPreloader.allowsPrefetch(connected: connected, constrained: constrained,
                                                          weakLink: weakLink)
        if !connected { waitingForNetwork = true }
        if waitingForNetwork && allowsPrefetch {
            waitingForNetwork = false
            toolReconnectID &+= 1
        }
        resumeLearningPreloads()
    }

    func resumeLearningPreloads() {
        guard !closed, learningPrepared else { return }
        guard allowsPrefetch, !ProcessInfo.processInfo.isLowPowerModeEnabled else {
            learningPreloader.pause()
            return
        }
        learningPreloader.resume(after: .seconds(1), allowed: { [weak self] in
            guard let self else { return false }
            return !self.closed && self.allowsPrefetch && !ProcessInfo.processInfo.isLowPowerModeEnabled
        }, prepare: { [weak self] platform in
            guard let self, !self.closed, !Task.isCancelled else { return }
            switch platform {
            case .chaoxing: await self.chaoxingPreparation?.value
            case .pta: await self.pta.waitForPreload()
            case .educg: await self.educg.waitForPreload()
            case .weLearn: await self.weLearn.waitForPreload()
            case .zhihuishu: await self.zhihuishu.waitForPreload()
            }
        }) { [weak self] platform in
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
        var originalClient: WUSTLoginClient?
        return try await chaoxingTasks.load(force: Self.isManualRefresh) { confirming in
            try self.checkOpen()
            guard self.chaoxingReady else { throw CancellationError() }
            if confirming {
                guard !self.accountFrozen, try self.chaoxingMode().canRead, let current = originalClient,
                      (self.sites.client(for: .chaoxing) ?? self.session?.client) === current
                else { throw CancellationError() }
                let result = try await current.fetchCourseTasks()
                try self.checkOpen()
                guard !self.accountFrozen, (self.sites.client(for: .chaoxing) ?? self.session?.client) === current else { throw CancellationError() }
                return .init(tasks: result.exams + result.assignments, missing: result.missingLists)
            }
            do {
                #if DEBUG
                StartupTraffic.mark("ChaoxingTasks")
                #endif
                let result = try await self.withChaoxingSession { current in
                    originalClient = current
                    return try await self.sites.read(.chaoxing, using: current, authenticate: { destination in
                        guard self.chaoxingAccess.allowsAutomaticLogin else { throw ChaoxingInboxError.loginForm }
                        return try await self.authenticateSite(destination)
                    }) {
                        try await $0.fetchCourseTasks()
                    }
                }
                originalClient = self.sites.client(for: .chaoxing) ?? originalClient
                return .init(tasks: result.exams + result.assignments, missing: result.missingLists)
            } catch {
                try self.checkOpen()
                switch error {
                case let failure as WUSTFailure where [.siteLogin, .expired].contains(failure.code):
                    self.chaoxingReady = false
                    self.chaoxingFailure = campusErrorMessage(failure)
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
        } catch where WUSTOperation.inbox.failure(for: error).code == .siteLogin {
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
            sites.confirm(.chaoxing, using: verified)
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

    func sharedNoticePage(source: NoticeSource, page: URL?,
                          fetch: @escaping @MainActor () async throws -> NoticePage) async throws -> NoticePage {
        try await noticePages.load(NoticeKey(source: source, page: page),
                                   generation: await cache.state().generation, fetch: fetch)
    }

    func readNotice<Value: Sendable>(
        at url: URL, _ read: @Sendable (URLSession) async throws -> Value
    ) async throws -> Value {
        let site: SchoolLoginDestination = url.host?.lowercased() == NoticeSource.campus.listURL.host
            ? .campusNotices : .personalCenter
        do {
            return try await siteRead(site) { owner in
                do { return try await owner.withSchoolSession(perform: read) }
                catch where WUSTOperation.notice.failure(for: error).code == .expired {
                    throw site.signInRequired
                }
            }
        } catch where WUSTOperation.login.failure(for: error).code == .expired {
            throw NoticeError.authenticationRequired
        }
    }

    func fetchShuttleSchedule() async throws -> CampusShuttleSchedule {
        try await siteRead(.campusShuttle) { try await $0.fetchCampusShuttleSchedule() }
    }

    /// Security settings use the signed-in account. The school may still require
    /// a separate verification for registering or removing a credential.
    func securitySession(for account: String, password: String? = nil, bindingToken: Bool = false,
                         present: (SecondaryVerificationModel) -> Void) async throws -> WUSTLoginClient {
        try checkOpen()
        guard account == studentID else { throw WUSTLoginClientError.studentIDMismatch }
        guard !accountFrozen else { throw AuthServerCredentialError.accountFrozen }
        retryFailedRecovery()
        if pendingVerification == nil {
            do {
                return try await Self.$isManualRefresh.withValue(false) {
                    if let password, !password.isEmpty {
                        // An explicit retry still checks all restored CAS credentials first.
                        return try await readySession(recoveringSite: .personalCenter, suppliedPassword: password).client
                    }
                    return try await siteRead(.personalCenter) { client in
                        do { _ = try await client.fetchStudentDisplayProfile() }
                        catch where WUSTOperation.login.failure(for: error).code == .expired { throw PersonalCenterError.authenticationRequired }
                        return client
                    }
                }
            } catch is SecondaryVerificationRequired {
                // Present the existing challenge in this sheet, leaving other waiters attached.
            }
        }
        try checkOpen()
        guard let model = pendingVerification else { throw CancellationError() }
        if requestedVerification == nil, settingsVerificationID == nil {
            if bindingToken { try model.prepareTokenSetup() }
            settingsVerificationID = model.id
            defer { settingsVerificationID = nil }
            present(model)
            return try await waitForVerification(model).client
        }
        return try await waitForVerification(model).client
    }

    private func authenticateSite(
        _ destination: SchoolLoginDestination, attemptedTicketOn previous: WUSTLoginClient? = nil
    ) async throws -> WUSTLoginClient {
        try checkOpen()
        guard !accountFrozen else { throw AuthServerCredentialError.accountFrozen }
        do {
            // The service alone expired. Exchange a fresh ticket on the existing
            // transport before checking whether the account itself needs recovery.
            if destination != .personalCenter, let current = session?.client, current !== previous, recovery == nil,
               try await current.prepareSchoolService(destination, refreshing: true) {
                try checkOpen()
                if session?.client === current {
                    await updateCookies(using: current)
                    try checkOpen()
                    return current
                }
            }
            let renewed = try await readySession(recoveringSite: destination)
            try checkOpen()
            guard destination != .personalCenter else { return renewed.client }
            if renewed.credentialSite == destination {
                // The direct CAS callback may already have established this
                // service. Never consume another ticket before the first read.
                if destination == .chaoxing || destination == .campusNotices { return renewed.client }
                let established = await !renewed.client.serviceCookies(for: destination).isEmpty
                try checkOpen()
                if established { return renewed.client }
            }
            guard try await renewed.client.prepareSchoolService(destination, refreshing: true) else {
                throw destination.signInRequired
            }
            try checkOpen()
            return renewed.client
        } catch {
            try checkOpen()
            if WUSTOperation.login.failure(for: error).code == .frozen { accountFrozen = true }
            throw Self.siteRenewalError(error, destination: destination)
        }
    }

    static func siteRenewalError(_ error: Error, destination: SchoolLoginDestination) -> Error {
        switch error {
        case is SecondaryVerificationRequired:
            return WUSTOperation.login.failure(for: WUSTFailureReason.business(.codeRequired))
        case let failure as WUSTFailure where [.expired, .credentials, .incomplete, .challengeExpired].contains(failure.code):
            return destination.signInRequired
        case WUSTLoginClientError.notAuthenticated, AuthServerCredentialError.invalidCredentials,
             AuthServerLoginError.loginNotCompleted, AuthServerReAuthError.challengeExpired:
            return destination.signInRequired
        default:
            return error
        }
    }

    private static func isTeachingSessionRejection(_ error: Error) -> Bool {
        switch error {
        case let failure as WUSTFailure:
            (failure.service == .teaching || failure.service == .authentication) && failure.code == .expired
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
        guard matchesInitialAccount else { throw WUSTLoginClientError.studentIDMismatch }
    }

    /// WF discards the live transport on a verified identity mismatch. A rejected
    /// candidate, in contrast, leaves the installed client usable. Never evict a
    /// working account just because a different client failed to bind.
    private func discardMismatchedSession(_ client: WUSTLoginClient) async {
        do {
            try await client.withSchoolSession { _ in () }
            return
        } catch where WUSTOperation.login.failure(for: error).code == .expired {
            guard !closed else { return }
        } catch { return }
        let primary = session?.client === client
        let personal = sites.client(for: .personalCenter) === client
        guard primary || personal else { return }
        var snapshot = savedSession
        if primary {
            session = nil
            shuttlePortalStore = nil
            snapshot.campus = []
            snapshot.loginUserAgent = nil
        }
        if personal {
            snapshot.personal = []
            snapshot.personalUserAgent = nil
        }
        for site in [SchoolLoginDestination.personalCenter, .secondClass, .campusShuttle, .library, .campusNotices, .chaoxing]
            where sites.client(for: site) === client {
            sites.invalidate(site)
        }
        persistCookies(snapshot)
        // A temporarily unavailable vault must not re-enable the rejected session in memory.
        savedSession = snapshot
        rememberRecoveryFailure(WUSTLoginClientError.studentIDMismatch)
    }

    func retryFailedRecovery() {
        lastRecoveryError = nil
    }

    // A rejected session is independent of the periodic refresh schedule.
    // Coalesce bursts without suppressing later attempts for the whole 50 minutes.
    private func rememberRecoveryFailure(_ error: Error) {
        let until = Self.isSecurityFailure(error) ? nextRefreshAt : min(nextRefreshAt, .now.addingTimeInterval(30))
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

    // A short trip to another app does not invalidate a verified business session.
    // Missing sessions still enter the shared recovery path immediately.
    func maintainWhileActive() async {
        if session == nil, nextRefreshAt > .now, !Task.isCancelled, !closed {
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
            try? await checkForegroundSession()
            if nextRefreshAt <= .now {
                nextRefreshAt = .now.addingTimeInterval(Self.refreshInterval)
            }
        }
    }

    func close(preservingZhihuishuConsent: Bool = false, replacingSameAccount: Bool = false) {
        guard !closed else { return }
        closed = true
        noticePages.close()
        gradeOptions.close()
        credits.close()
        libraryStatistics.close()
        examOptions.close()
        examSchedules.close()
        gradeReports.close()
        loanPages.close()
        campusCard.close()
        zhihuishu.close(preservingConsent: preservingZhihuishuConsent, preservingSnapshot: replacingSameAccount)
        chaoxingRetry.cancel()
        learningPreloader.stop()
        chaoxingTasks.cancel()
        chaoxingPreparation?.cancel()
        weLearn.close()
        pta.close()
        educg.close()
        recovery?.cancel()
        if !replacingSameAccount, !LearningSync(studentID: studentID).enabled {
            let store: LearningSessionStore<[ChaoxingCookie]> = chaoxingAccess.sessions()
            _ = store.deleteSnapshot()
        }
        personalRestore?.cancel()
        personalRestore = nil
        sites.close()
        if let client = abandonPendingVerificationNow() {
            Task { await client.cancelReAuthLogin() }
        }
        identityCodes.close()
        profile.close()
        savedSession = .init()
        shuttlePortalStore = nil
        // A same-account replacement has already committed its new snapshot.
        if !replacingSameAccount, matchesInitialAccount {
            try? WUSTAccount.cacheSession([], studentID: studentID, in: context)
        }
        if let client = session?.client { Task { try? await client.logout() } }
        session = nil
    }

    private func readySession(
        replacing rejectedClient: WUSTLoginClient? = nil,
        recoveringSite site: SchoolLoginDestination? = nil,
        suppliedPassword: String? = nil
    ) async throws -> AuthenticatedSession {
        try checkOpen()
        guard !accountFrozen else { throw AuthServerCredentialError.accountFrozen }
        try restoreSnapshotIfNeeded()
        if let session, site == nil, session.client !== rejectedClient { return session }
        if let recovery { return try await awaitRecovery(recovery) }
        if let pendingVerification { return try await resolveVerification(pendingVerification) }
        if let failure = lastRecoveryError, failure.until > .now {
            throw failure.error
        }

        // Install the task before the first actor hop. Teaching and non-teaching
        // services must join the same login, including its secondary verification.
        let task = Task {
            defer { recovery = nil }
            var attemptedLogin = false
            nextRefreshAt = .now.addingTimeInterval(Self.refreshInterval)
            do {
                #if DEBUG
                LoginDiagnostics.record("teaching recovery started destination=\(site ?? .teaching)")
                #endif
                let renewed = try await recover(tryCachedTeachingSession: rejectedClient == nil && site == nil,
                                                destination: site ?? .teaching, suppliedPassword: suppliedPassword,
                                                willLogin: {
                    try self.checkOpen()
                    guard !self.accountFrozen else { throw AuthServerCredentialError.accountFrozen }
                    // A connectivity event may reuse tickets, never submit credentials.
                    guard !Self.isReconnectRead else { throw CancellationError() }
                    // Local key absence can fall back within the same recovery.
                    if !attemptedLogin { try self.silentLoginCooldown.reserve() }
                    attemptedLogin = true
                })
                try checkOpen()
                if site != nil, !renewed.renewedWithCredential, session != nil {
                    // A verified personal-center client is enough to issue site tickets.
                    // Keep an independent, working teaching session in place.
                    try sites.install(renewed.client, for: .personalCenter)
                    await updatePersonalCookies(using: renewed.client)
                } else {
                    let snapshot = try await WUSTAccount.SessionSnapshot.capture(from: renewed.client)
                    try useSchoolSession(renewed, snapshot: snapshot)
                }
                try checkOpen()
                lastRecoveryError = nil
                #if DEBUG
                LoginDiagnostics.record("teaching recovery succeeded credential=\(renewed.renewedWithCredential)")
                #endif
                return renewed
            } catch {
                try checkOpen()
                let code = WUSTOperation.login.failure(for: error).code
                if code == .frozen { accountFrozen = true }
                if attemptedLogin && (code == .unauthorized || code == .limited) {
                    silentLoginCooldown.pause()
                }
                #if DEBUG
                LoginDiagnostics.record("teaching recovery failed \(LoginDiagnostics.failure(error))")
                #endif
                // Site renewals are serialized. A second queued site must also see
                // the failed account login, even when the response was inconclusive.
                // A ticket error alone does not block another service.
                if !campusReadCancelled(error), !(error is SecondaryVerificationRequired),
                   attemptedLogin || Self.isSecurityFailure(error) || (site == nil && !Self.isNetworkFailure(error)) {
                    rememberRecoveryFailure(error)
                }
                throw error
            }
        }
        recovery = task
        return try await awaitRecovery(task)
    }

    private func useSchoolSession(_ renewed: AuthenticatedSession, snapshot: WUSTAccount.SessionSnapshot) throws {
        try checkOpen()
        guard !accountFrozen else { throw AuthServerCredentialError.accountFrozen }
        if renewed.renewedWithCredential {
            sites.invalidate(.personalCenter)
            shuttlePortalStore = nil
        }
        // Only participants of this specific recovery need the credential marker.
        session = AuthenticatedSession(client: renewed.client)
        saveCookies(snapshot, replacingPersonal: renewed.renewedWithCredential)
    }

    private func awaitRecovery(_ task: Task<AuthenticatedSession, Error>) async throws -> AuthenticatedSession {
        do {
            let result = try await task.value
            try checkOpen()
            return result
        } catch is SecondaryVerificationRequired where Self.isManualRefresh {
            guard let pendingVerification else { throw CancellationError() }
            return try await resolveVerification(pendingVerification)
        }
    }

    private func resolveVerification(_ model: SecondaryVerificationModel) async throws -> AuthenticatedSession {
        try checkOpen()
        guard Self.isManualRefresh else {
            throw SecondaryVerificationRequired(isAutomaticOTPFailure: false,
                                                automaticRecoveryFailure: model.automaticRecoveryFailure)
        }
        if settingsVerificationID != model.id { requestedVerificationID = model.id }
        return try await waitForVerification(model)
    }

    /// True for failures that say nothing about whether the credentials are still valid: no
    /// route, a timeout, a broken connection. Falling through to a password or passkey login
    /// would burn a second-factor challenge on a problem the network caused, and could even
    /// register the account as signed out. The caller keeps its session and retries later.
    private static func isNetworkFailure(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        let code: URLError.Code
        if let urlError = error as? URLError { code = urlError.code }
        else if let failure = error as? WUSTFailure, case .network(let value) = failure.reason { code = value }
        else { return false }
        switch code {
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
        if let failure = error as? WUSTFailure, [.redirect, .accountMismatch, .frozen].contains(failure.code) { return true }
        switch error {
        case AuthServerCredentialError.accountFrozen, AuthServerLoginError.responseFailure(.unexpectedHost),
             AuthServerPasskeyError.invalidRelyingParty, AuthServerPasskeyError.unexpectedRedirect,
             WUSTLoginClientError.studentIDMismatch:
            return true
        default: break
        }
        let code: URLError.Code
        if let urlError = error as? URLError { code = urlError.code }
        else if let failure = error as? WUSTFailure, case .network(let value) = failure.reason { code = value }
        else { return false }
        switch code {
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

    /// Keep cookie jars separate: two CASTGCs from different logins must never be
    /// combined. A failed business request can also remove a cookie from the live
    /// jar, so try the last persisted account snapshot before spending credentials.
    private func recoverySources() async throws -> [(cookies: [CampusCookie], agent: String?)] {
        var sources: [(cookies: [CampusCookie], agent: String?)] = []
        func add(_ snapshot: [CampusCookie], _ agent: String?) {
            let school = snapshot.filter {
                $0.isSchoolAuthenticationCookie && $0.restore(at: .now) != nil
            }.sorted { ($0.domain, $0.path, $0.name) < ($1.domain, $1.path, $1.name) }
            guard school.contains(where: { $0.name != "MULTIFACTOR_BROWSER_FINGERPRINT" && !$0.value.isEmpty }),
                  !sources.contains(where: { $0.cookies == school && $0.agent == agent }) else { return }
            sources.append((school, agent))
        }
        if let client = session?.client, let live = try? await WUSTAccount.SessionSnapshot.capture(from: client) {
            add(live.campus, live.loginUserAgent)
        }
        try checkOpen()
        add(cookies, savedSession.loginUserAgent)
        add(personalCookies, savedSession.personalUserAgent)
        return sources
    }

    private func recover(tryCachedTeachingSession: Bool, destination: SchoolLoginDestination,
                         suppliedPassword: String?, willLogin: () throws -> Void) async throws -> AuthenticatedSession {
        var cookieFailure: Error = WUSTLoginClientError.notAuthenticated
        if tryCachedTeachingSession, cookies.contains(where: { $0.isTeachingCookie && $0.restore(at: .now) != nil }) {
            let original = savedSession
            do {
                let restored = try await Self.restoreTeachingSession(
                    cookies: cookies, studentID: studentID, exchangeTicket: false, loginUserAgent: savedSession.loginUserAgent
                ) { try self.makeClient($0, .teaching) }
                return AuthenticatedSession(client: restored)
            } catch where WUSTOperation.login.failure(for: error).code == .accountMismatch {
                try checkOpen()
                if session == nil, savedSession == original {
                    var snapshot = original
                    snapshot.campus = []
                    snapshot.loginUserAgent = nil
                    persistCookies(snapshot)
                    savedSession = snapshot
                }
                throw WUSTLoginClientError.studentIDMismatch
            } catch where Self.isTeachingSessionRejection(error) {
                cookieFailure = error
            }
        }
        let sources = try await recoverySources()
        if destination == .teaching {
            for source in sources {
                try checkOpen()
                do {
                    let exchanged = try await Self.restoreTeachingSession(
                        cookies: source.cookies, studentID: studentID, exchangeTicket: true, loginUserAgent: source.agent
                    ) { try self.makeClient($0, .teaching) }
                    return AuthenticatedSession(client: exchanged)
                } catch where Self.isTeachingSessionRejection(error) {
                    cookieFailure = error
                }
            }
        }
        // A failed exchange cannot authorize password/passkey submission. Only CAS
        // itself may do that. Network, gateway, parsing and profile errors propagate.
        #if DEBUG
        if destination == .campusShuttle {
            LoginDiagnostics.record("shuttle independentCAS candidates=\(sources.count)")
        }
        #endif
        for source in sources {
            try checkOpen()
            let candidate = try makeClient(studentID, .personalCenter)
            let school = source.cookies.compactMap { $0.restore(at: .now) }
            let accepted = try await candidate.restoreSchoolSSOSession(school, loginUserAgent: source.agent)
            #if DEBUG
            if destination == .campusShuttle {
                let hasTGC = school.contains { $0.name == "CASTGC" && !$0.value.isEmpty }
                LoginDiagnostics.record("shuttle independentCAS hasTGC=\(hasTGC) accepted=\(accepted)")
            }
            #endif
            if accepted {
                return AuthenticatedSession(client: candidate)
            }
        }
        try checkOpen()
        if let suppliedPassword, !suppliedPassword.isEmpty {
            try willLogin()
            let loggedIn = try await loginWithPassword(suppliedPassword, destination: destination)
            return AuthenticatedSession(client: loggedIn, credentialSite: destination)
        }
        let silentBinding = try await preferredSilentBinding()
        if let binding = silentBinding {
            try willLogin()
            #if DEBUG
            StartupTraffic.credentialAttempt()
            LoginDiagnostics.record("\(destination) passkey started")
            #endif
            ShuttleDiagnostics.record("passkey authentication started")
            let candidate = try makeClient(studentID, destination)
            var passkeyAuthenticated = false
            do {
                return try await withTaskCancellationHandler {
                    try await SchoolPasskey.authenticate(binding: binding, studentID: studentID,
                                                         client: candidate, mode: .silentExperiment, destination: destination)
                    passkeyAuthenticated = true
                    ShuttleDiagnostics.record("passkey authentication completed; checking account")
                    try await CampusAuthentication.checkTeachingAccountIfAvailable(using: candidate, studentID: studentID)
                    try checkOpen()
                    return AuthenticatedSession(client: candidate, credentialSite: destination)
                } onCancel: {
                    Task { try? await candidate.logout() }
                }
            } catch where campusReadCancelled(error) {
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
                                         isAutomaticOTPFailure: [.wrongCode, .otpLimit].contains(WUSTOperation.login.failure(for: error).code))
                }
                try? await candidate.logout()
                // Only a missing local credential or unavailable challenge can
                // fall back to a password. An ambiguous response may follow a
                // successful submission and must not cause another CAS login.
                guard destination == .teaching, !passkeyAuthenticated else { throw error }
                let code = WUSTOperation.login.failure(for: error).code
                guard code == .localKeyUnavailable || code == .passkeyUnavailable else { throw error }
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
        try willLogin()
        #if DEBUG
        StartupTraffic.credentialAttempt()
        LoginDiagnostics.record("\(destination) password authentication started")
        #endif
        ShuttleDiagnostics.record("password authentication started after credential selection")
        let loggedIn = try await loginWithPassword(password, destination: destination)
        return AuthenticatedSession(client: loggedIn, credentialSite: destination)
    }

    private func loginWithPassword(_ password: String, destination: SchoolLoginDestination) async throws -> WUSTLoginClient {
        try checkOpen()
        let candidate = try makeClient(studentID, destination)
        do {
            return try await withTaskCancellationHandler {
                // WF keeps any captcha retries on the same transport and login form.
                let outcome = try await candidate.login(
                    password: password, maxSliderAttempts: destination == .teaching ? 3 : 1, destination: destination
                )
                if case .codeRequired = outcome {
                    guard let challenge = await candidate.pendingReAuthChallenge else { throw WUSTLoginClientError.staleVerification }
                    let rejected = await candidate.automaticReAuthFailure?.stage == .rejected
                    throw try await hold(candidate, destination: destination, challenge: challenge, isAutomaticOTPFailure: rejected)
                }
                try await CampusAuthentication.checkTeachingAccountIfAvailable(using: candidate, studentID: studentID)
                try checkOpen()
                return candidate
            } onCancel: {
                Task { try? await candidate.logout() }
            }
        } catch let held as SecondaryVerificationRequired {
            throw held
        } catch let failure as WUSTFailure {
            switch failure.code {
            case .credentials:
                savedPasswordRejected = true
                throw WUSTLoginClientError.notAuthenticated
            case .frozen: throw AuthServerCredentialError.accountFrozen
            case .accountMismatch:
                savedPasswordRejected = true
                throw WUSTLoginClientError.studentIDMismatch
            case .incomplete: throw WUSTLoginClientError.notAuthenticated
            default: throw failure
            }
        } catch where WUSTOperation.login.failure(for: error).code == .credentials {
            savedPasswordRejected = true
            throw WUSTLoginClientError.notAuthenticated
        } catch where WUSTOperation.login.failure(for: error).code == .accountMismatch {
            savedPasswordRejected = true
            throw WUSTLoginClientError.studentIDMismatch
        } catch where campusReadCancelled(error) {
            throw CancellationError()
        } catch {
            if Self.isNetworkFailure(error) || Self.isSecurityFailure(error) { throw error }
            if let challenge = await candidate.pendingReAuthChallenge {
                throw try await hold(candidate, destination: destination, challenge: challenge,
                                     isAutomaticOTPFailure: [.wrongCode, .otpLimit].contains(WUSTOperation.login.failure(for: error).code))
            }
            if error as? AuthServerLoginError == .loginNotCompleted ||
                error as? AuthServerLoginError == .teachingSessionNotEstablished ||
                Self.isTeachingSessionRejection(error) {
                throw WUSTLoginClientError.notAuthenticated
            }
            throw error
        }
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
            ShuttleDiagnostics.record("automatic reauth stopped: stage=\(failure.stage.rawValue), type=\(failure.errorType ?? "-"), code=\(failure.errorCode.map(String.init) ?? "-")")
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
        let result = try await verificationWaiters.wait { pendingVerification === model && !closed }
        try checkOpen()
        return result
    }

    /// Ignore callbacks from a challenge that has already been replaced.
    func resumePendingVerification(id: UUID) async {
        guard let model = pendingVerification, model.id == id, !closed else { return }
        // The generation stays "pending" until the snapshot is read, so no request starts a new
        // login in between and `abandon` can still find this model.
        do {
            try await CampusAuthentication.checkTeachingAccountIfAvailable(using: model.client, studentID: studentID)
            let snapshot = try await WUSTAccount.SessionSnapshot.capture(from: model.client)
            try checkOpen()
            guard pendingVerification === model, model.id == id else { return }
            let renewed = AuthenticatedSession(client: model.client, credentialSite: verificationSite)
            try useSchoolSession(renewed, snapshot: snapshot)
            lastRecoveryError = nil
            if verificationSite != .teaching { try sites.install(model.client, for: verificationSite) }
            pendingVerification = nil
            verificationWaiters.finish(.success(renewed))
        } catch {
            guard pendingVerification === model else { return }
            pendingVerification = nil
            if WUSTOperation.login.failure(for: error).code == .frozen { accountFrozen = true }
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
        let snapshot = try await WUSTAccount.SessionSnapshot.capture(from: client)
        return try await Self.restoreTeachingSession(cookies: snapshot.campus, studentID: studentID, exchangeTicket: false,
                                                     loginUserAgent: snapshot.loginUserAgent, makeClient: makeClient)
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
        } catch where WUSTOperation.login.failure(for: error).code == .frozen {
            accountFrozen = true
            throw AuthServerCredentialError.accountFrozen
        }
        try checkOpen()
        guard !accountFrozen else { throw AuthServerCredentialError.accountFrozen }
        try sites.install(candidate, for: .library)
        await updateService(.library, using: candidate)
        try checkOpen()
    }

    /// Remember a failed portal preparation only for this read and this client.
    /// A business rejection must still check account SSO before any credential use.
    private func restoreServiceIfNeeded(
        _ site: SchoolLoginDestination, using current: WUSTLoginClient
    ) async throws -> WUSTLoginClient? {
        guard sites.client(for: site) == nil else { return nil }
        let saved = cookies.filter { $0.serviceSite == site }.compactMap { $0.restore(at: .now) }
        if try await current.restoreServiceCookies(saved, for: site) { return nil }
        try checkOpen()
        guard sites.client(for: site) == nil, session?.client === current else { return nil }
        // The initial WF check needs a CASTGC. Without it, false may simply
        // mean no GET was sent. Allow the wider post-rejection cookie check.
        let hasGrant = site == .campusShuttle && cookies.contains {
            $0.isSchoolAuthenticationCookie && $0.name == "CASTGC" && !$0.value.isEmpty && $0.restore(at: .now) != nil
        }
        let prepared = try await current.prepareSchoolService(site)
        try checkOpen()
        guard site == .campusShuttle else { return nil }
        #if DEBUG
        LoginDiagnostics.record("shuttle initialTicket hasTGC=\(hasGrant) prepared=\(prepared)")
        #endif
        return hasGrant && !prepared ? current : nil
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
            let candidate = try makeClient(studentID, .personalCenter)
            let accepted: Bool
            do {
                accepted = try await candidate.restorePersonalCenterSession(saved, loginUserAgent: savedSession.personalUserAgent)
            } catch where WUSTOperation.login.failure(for: error).code == .accountMismatch {
                try checkOpen()
                if personalCookies == original { savePersonalCookies([]) }
                throw WUSTLoginClientError.studentIDMismatch
            }
            try checkOpen()
            guard !accountFrozen, sites.client(for: .personalCenter) == nil, personalCookies == original else { return }
            guard accepted else { return }
            try sites.install(candidate, for: .personalCenter)
            await updatePersonalCookies(using: candidate)
        }
        personalRestore = task
        try await task.value
    }

    private func updatePersonalCookies(using client: WUSTLoginClient) async {
        guard let snapshot = try? await WUSTAccount.SessionSnapshot.capture(from: client) else { return }
        guard !closed, !Task.isCancelled, sites.client(for: .personalCenter) === client else { return }
        savePersonalCookies(snapshot.campus, agent: snapshot.loginUserAgent)
    }

    private func savePersonalCookies(_ snapshot: [CampusCookie], agent: String? = nil) {
        var next = savedSession
        next.personal = snapshot.filter { $0.isSchoolAuthenticationCookie && $0.restore(at: .now) != nil }
        next.personalUserAgent = next.personal.isEmpty ? nil : agent
        persistCookies(next)
    }

    private func updateService(_ site: SchoolLoginDestination, using client: WUSTLoginClient) async {
        let snapshot = await client.serviceCookies(for: site).compactMap(CampusCookie.init)
        guard !closed, !Task.isCancelled, (sites.client(for: site) ?? session?.client) === client else { return }
        saveServiceCookies(snapshot, for: site)
    }

    private func saveServiceCookies(_ snapshot: [CampusCookie], for site: SchoolLoginDestination) {
        let saved = snapshot.filter { $0.serviceSite == site && $0.restore(at: .now) != nil }
        var next = savedSession
        next.campus = cookies.filter { $0.serviceSite != site } + saved
        persistCookies(next)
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
        guard matchesInitialAccount, !closed, !Task.isCancelled else { return nil }
        let current = session?.client
        let snapshot: [CampusCookie]?
        if let current {
            snapshot = try? await WUSTAccount.SessionSnapshot.capture(from: current).campus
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
        guard let snapshot = try? await WUSTAccount.SessionSnapshot.capture(from: client) else { return }
        guard !closed, !Task.isCancelled, session?.client === client else { return }
        saveCookies(snapshot)
    }

    private func saveCookies(_ snapshot: WUSTAccount.SessionSnapshot, replacingPersonal: Bool = false) {
        // Only successful service reads may replace their own cookies.
        var next = savedSession
        next.campus = snapshot.campus.filter { $0.serviceSite == nil } + cookies.filter { $0.serviceSite != nil }
        next.loginUserAgent = snapshot.loginUserAgent
        if replacingPersonal {
            next.personal = []
            next.personalUserAgent = nil
        }
        persistCookies(next)
    }

    private func persistCookies(_ snapshot: WUSTAccount.SessionSnapshot) {
        guard !closed, snapshot != savedSession else { return }
        do {
            try WUSTAccount.cacheSessionSnapshot(snapshot, studentID: studentID, in: context)
            savedSession = snapshot
        } catch {
            // Retry saving on the next foreground session check.
        }
    }

    /// Rebind only account-scoped cookies. The WF client keeps school-only access
    /// separate from teaching access until it can validate a teaching session.
    static func restoreTeachingSession(
        cookies: [CampusCookie], studentID: String, exchangeTicket: Bool, loginUserAgent: String? = nil,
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
                result = try await client.exchangeSchoolCookiesForTeachingSession(usable, loginUserAgent: loginUserAgent)
            } else {
                result = try await client.adoptUndergraduateWebSession(usable, loginUserAgent: loginUserAgent)
            }
            try Task.checkCancellation()
            guard result.isSignedIn else { throw WUSTLoginClientError.notAuthenticated }
            try await CampusAuthentication.checkTeachingAccountIfAvailable(using: client, studentID: studentID)
            try Task.checkCancellation()
        } catch let failure as WUSTFailure where failure.service == .authentication && failure.code == .incomplete {
            throw WUSTLoginClientError.notAuthenticated
        } catch UndergraduateAuthServiceError.cookieMissing,
                UndergraduateAuthServiceError.teachingCookieNotReceived,
                UndergraduateAuthServiceError.teachingCookieScopeMismatch,
                UndergraduateAuthServiceError.cookieCopyFailed,
                UndergraduateAuthServiceError.cookieLostDuringValidation,
                UndergraduateAuthServiceError.sessionRedirected,
                UndergraduateAuthServiceError.invalidSession {
            throw WUSTLoginClientError.notAuthenticated
        }
        return client
    }
}
