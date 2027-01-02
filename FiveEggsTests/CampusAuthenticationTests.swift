import Foundation
import SwiftData
import Synchronization
import Testing
@testable import WUSTFoundation
@testable import FiveEggs

@MainActor
struct CampusAuthenticationTests {
    @Test func smsBindingRestoresOnlyUnderVerifiedStudentID() async throws {
        let initial = try makeClient(protocolClass: AlignmentProtocol.self)
        _ = try await initial.adoptUndergraduateWebSession(cookies())
        let rebound = try await CampusSession.bindSMSClient(initial, studentID: "test-account") { id in
            #expect(id == "test-account")
            return try makeClient(protocolClass: AlignmentProtocol.self)
        }
        #expect(rebound !== initial)
        #expect(try await rebound.fetchStudentInfo().studentID == "test-account")
        await #expect(throws: WUSTLoginClientError.studentIDMismatch) {
            try await CampusSession.bindSMSClient(initial, studentID: "wrong") { _ in
                try makeClient(protocolClass: AlignmentProtocol.self)
            }
        }
    }

    @Test func httpRestoreValidatesTeachingIdentityAndRejectsCrossAccount() async throws {
        let saved = try cookies().compactMap(CampusCookie.init)
        let client = try await CampusSession.restoreTeachingSession(cookies: saved, studentID: "test-account", exchangeTicket: false) {
            _ in try makeClient(protocolClass: AlignmentProtocol.self)
        }
        #expect(try await client.fetchStudentInfo().studentID == "test-account")
        await #expect(throws: WUSTLoginClientError.studentIDMismatch) {
            try await CampusSession.restoreTeachingSession(cookies: saved, studentID: "other", exchangeTicket: false) {
                _ in try makeClient(protocolClass: AlignmentProtocol.self)
            }
        }
    }

    @Test func schoolOnlyCookiesAndForcedExchangeUseHTTP() async throws {
        let school = try #require(HTTPCookie(properties: [.domain: ".wust.edu.cn", .path: "/",
            .name: "synthetic-sso", .value: "fixture-school", .secure: "TRUE"]))
        for forced in [false, true] {
            var saved = [school]
            if forced { saved += try cookies() }
            let client = try await CampusSession.restoreTeachingSession(
                cookies: saved.compactMap(CampusCookie.init), studentID: "test-account", exchangeTicket: forced
            ) { _ in try makeClient(protocolClass: ExchangeProtocol.self) }
            #expect(try await client.fetchStudentInfo().studentID == "test-account")
        }
    }

    @Test func forcedExchangeDoesNotReuseTeachingCookies() async throws {
        let saved = try cookies().compactMap(CampusCookie.init).filter(\.isTeachingCookie)
        await #expect(throws: WUSTLoginClientError.notAuthenticated) {
            try await CampusSession.restoreTeachingSession(cookies: saved, studentID: "test-account", exchangeTicket: true) { _ in
                Issue.record("A teaching cookie alone cannot start a CAS exchange")
                throw WUSTLoginClientError.notAuthenticated
            }
        }
    }

    @Test func httpRestoreKeepsSchoolAccessDuringMaintenance() async throws {
        let client = try await CampusSession.restoreTeachingSession(
            cookies: cookies().compactMap(CampusCookie.init), studentID: "test-account", exchangeTicket: false
        ) { _ in try makeClient(protocolClass: MaintenanceAlignmentProtocol.self) }
        #expect(try await client.fetchStudentNickname() == "示例昵称")
        await #expect {
            try await client.fetchStudentInfo()
        } throws: { ($0 as? WUSTFailure)?.code == .teachingUnavailable }
    }

    @Test func foregroundRejectionRunsRecoveryBeforeReportingSignInRequired() async throws {
        let client = try makeClient(protocolClass: AlignmentProtocol.self)
        let container = try ModelContainer(for: WUSTAccount.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let campus = CampusSession(studentID: "test-account", context: container.mainContext, client: client)
        // No cookies or credentials. The foreground check must attempt a restore once.
        #if DEBUG
        let id = UUID().uuidString
        await LoginDiagnostics.$requestID.withValue(id) {
            await #expect(throws: WUSTLoginClientError.notAuthenticated) {
                try await campus.checkForegroundSession()
            }
        }
        let events = UserDefaults.standard.stringArray(forKey: "campus.login.diagnostics") ?? []
        #expect(events.filter { $0.contains("[\(id)] teaching recovery started") }.count == 1)
        #else
        await #expect(throws: WUSTLoginClientError.notAuthenticated) {
            try await campus.checkForegroundSession()
        }
        #endif
        await #expect {
            _ = try await campus.loadIdentityCode()
        } throws: { ($0 as? WUSTFailure)?.code == .expired }
    }

    @Test func missingPersonalCenterClientTriesSchoolRecovery() async throws {
        let container = try ModelContainer(for: WUSTAccount.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let campus = CampusSession(studentID: UUID().uuidString, context: container.mainContext)
        await #expect(throws: WUSTLoginClientError.notAuthenticated) {
            _ = try await campus.loadIdentityCode()
        }
    }

    @Test func timetableLoginFormTriggersRecoveryButParserErrorsKeepClient() async throws {
        let client = try makeClient(protocolClass: AlignmentProtocol.self)
        let container = try ModelContainer(for: WUSTAccount.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let campus = CampusSession(studentID: "test-account", context: container.mainContext, client: client)
        await #expect(throws: TimetableError.tableNotFound) {
            try await campus.request(replay: .readOnly) { _ in throw TimetableError.tableNotFound }
        }
        let retained = try await campus.request { $0 }
        #expect(retained === client)
        await #expect(throws: WUSTLoginClientError.notAuthenticated) {
            try await campus.request(replay: .readOnly) { _ in throw TimetableError.authenticationRequired }
        }
    }

    @Test func renewalOnlyRequestsLoginForCredentialFailures() {
        func mapped(_ error: Error) -> Error {
            CampusSession.siteRenewalError(error, destination: .personalCenter)
        }
        for reason in [WUSTFailureReason.maintenance, .http(403), .inconsistent, .format, .loginPage] {
            let failure = WUSTOperation.personalProfile.failure(for: reason)
            #expect(mapped(failure) as? WUSTFailure == failure)
        }
        #expect((mapped(SecondaryVerificationRequired(isAutomaticOTPFailure: false)) as? WUSTFailure)?.code == .codeRequired)
        #expect(mapped(WUSTLoginClientError.notAuthenticated) as? PersonalCenterError == .authenticationRequired)
        #expect(mapped(StudentInfoParserError.tableNotFound) as? StudentInfoParserError == .tableNotFound)
        #expect(mapped(AuthServerLoginError.responseFailure(.invalidEncoding)) as? AuthServerLoginError == .responseFailure(.invalidEncoding))
        #expect(mapped(AuthServerPasskeyError.invalidRelyingParty) as? AuthServerPasskeyError == .invalidRelyingParty)
        #expect(mapped(WUSTLoginClientError.staleVerification) as? WUSTLoginClientError == .staleVerification)
        #expect(!campusErrorMessage(StudentInfoParserError.fieldNotFound("private")).contains("private"))
    }

    #if DEBUG
    @Test func exportedLoginFailures() async {
        let id = UUID()
        let marker = "[\(id.uuidString.prefix(8))]"
        await LoginDiagnostics.attempt("studentID", id: id) {
            LoginSessionDiagnostic.record(.authenticationResponse, cookies: [],
                                          url: URL(string: "https://private-host.invalid/private-path?ticket=private-ticket"),
                                          status: 401, diagnostics: { LoginDiagnostics.sessionEvent($0) })
            LoginDiagnostics.event("password", error: AuthServerCredentialError.invalidCredentials)
            LoginDiagnostics.event("sms", error: AuthServerLoginError.smsCodeRejected("private-message"))
            LoginDiagnostics.event("verification", error: AuthServerReAuthError.smsNotSent("private-message"))
            LoginDiagnostics.event("profile", error: StudentInfoParserError.fieldNotFound("private-field"))
            LoginDiagnostics.event("session", error: AuthServerLoginError.unexpectedStatusCode(503))
            LoginDiagnostics.event("network", error: URLError(.timedOut, userInfo: [NSLocalizedDescriptionKey: "private-url"]))
            let operation = LoginCompletion(fetch: { throw StudentInfoParserError.fieldNotFound("院系：") },
                                            cached: { _ in nil }, save: { _ in nil })
            _ = await operation.run(studentID: nil, allowPasswordless: false, web: false)
        }
        let lines = AppDebug.entries.filter { $0.contains(marker) }.joined(separator: "\n")
        for value in ["authenticationResponse HTTP=401", "invalidCredentials", "smsCodeRejected", "smsNotSent", "field=unknown", "HTTP=503",
                      "timedOut", "login.fetchProfile failed", "field=院系：", "durationMs="] {
            #expect(lines.contains(value))
        }
        #expect(!lines.contains("private-"))
    }

    @Test func loginDiagnosticsDescribeFailuresWithoutFieldValues() {
        let rejection = PasskeyRegistrationError.requestRejected(endpoint: "private-path", code: "private-code", reason: "private-token")
        let failure = WUSTOperation.registerPasskey.failure(for: rejection)
        let line = LoginDiagnostics.failure(failure)
        #expect(line.contains(failure.code.rawValue) && line.contains(failure.diagnosticID.uuidString))
        #expect(!line.contains("private-") && !campusErrorMessage(rejection).contains("private-"))
        #expect(LoginDiagnostics.failure(AuthServerLoginError.responseFailure(.unexpectedHost)) == "AuthServerLoginError.responseFailure.unexpectedHost")
        #expect(LoginDiagnostics.failure(WUSTLoginClientError.verificationMethodMismatch) == "WUSTLoginClientError.verificationMethodMismatch")
        #expect(LoginDiagnostics.failure(AuthServerPasskeyError.invalidChallenge) == "AuthServerPasskeyError.invalidChallenge")
        #expect(LoginDiagnostics.failure(StudentInfoParserError.fieldNotFound("private")) == "StudentInfoParserError.fieldNotFound field=unknown")
        #expect(LoginDiagnostics.failure(StudentInfoParserError.fieldNotFound("学号：")) == "StudentInfoParserError.fieldNotFound field=学号：")
        #expect(LoginDiagnostics.failure(TimetableError.unexpectedStatusCode(401)) == "TimetableError.unexpectedStatusCode HTTP=401")
    }
    #endif

    @Test func teachingMaintenanceDoesNotDiscardConfirmedSchoolSignIn() async throws {
        let client = try makeClient(protocolClass: MaintenanceAlignmentProtocol.self)
        let result = try await client.adoptUndergraduateWebSession(cookies())
        #expect(result.isSignedIn && !result.isTeachingReady)
        try await CampusAuthentication.checkTeachingAccountIfAvailable(using: client, studentID: "test-account")
        #expect(try await client.fetchStudentNickname() == "示例昵称")
    }

    @Test func availableTeachingRecordMustStillMatchTheAccount() async throws {
        let client = try makeClient(protocolClass: AlignmentProtocol.self)
        _ = try await client.adoptUndergraduateWebSession(cookies())
        await #expect(throws: WUSTLoginClientError.studentIDMismatch) {
            try await CampusAuthentication.checkTeachingAccountIfAvailable(using: client, studentID: "another-account")
        }
    }

    @Test func webAccountBindingRequiresAServerVerifiedStudentID() async throws {
        let client = try makeClient(protocolClass: MaintenanceAlignmentProtocol.self)
        let result = try await client.adoptUndergraduateWebSession(cookies())
        #expect(result.isSignedIn)

        await #expect {
            _ = try await CampusAuthentication.fetchVerifiedStudentInfo(using: client, studentID: "test-account")
        } throws: { ($0 as? WUSTFailure)?.code == .teachingUnavailable }

        let availableClient = try makeClient(protocolClass: AlignmentProtocol.self)
        _ = try await availableClient.adoptUndergraduateWebSession(cookies())
        await #expect(throws: WUSTLoginClientError.studentIDMismatch) {
            _ = try await CampusAuthentication.fetchVerifiedStudentInfo(using: availableClient, studentID: "another-account")
        }
        let verified = try await CampusAuthentication.fetchVerifiedStudentInfo(using: availableClient, studentID: "test-account")
        #expect(verified.studentID == "test-account")
    }

    @Test func signedOutIsNeverTreatedAsMaintenance() async throws {
        // No cookies at all: there is no school session WF could confirm.
        let client = try makeClient(protocolClass: MaintenanceAlignmentProtocol.self)
        await #expect {
            try await CampusAuthentication.checkTeachingAccountIfAvailable(using: client, studentID: "test-account")
        } throws: { ($0 as? WUSTFailure)?.code == .expired }
    }

    @Test func teachingOutageWithoutConfirmedSchoolSessionDoesNotBecomeMaintenance() async throws {
        // Teaching is down and the personal centre cannot confirm SSO either. WF must not
        // report `.schoolAuthenticated`, so there is no retained school session to use.
        let client = try makeClient(protocolClass: UnconfirmedSchoolProtocol.self)
        await #expect(throws: (any Error).self) {
            _ = try await client.adoptUndergraduateWebSession(cookies())
        }
        await #expect {
            try await client.fetchStudentNickname()
        } throws: { ($0 as? WUSTFailure)?.code == .expired }
    }

    @Test func teachingMaintenanceKeepsTheSessionAndIndependentServices() async throws {
        // End to end through CampusSession: a teaching query surfaces the typed maintenance
        // error, the client is neither replaced nor signed out, and a school-only service
        // still works on that very client.
        let client = try makeClient(protocolClass: MaintenanceAlignmentProtocol.self)
        let container = try ModelContainer(for: WUSTAccount.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let campus = CampusSession(studentID: "test-account", context: container.mainContext, client: client)
        _ = try await client.adoptUndergraduateWebSession(cookies())

        await #expect(throws: WUSTLoginClientError.teachingSessionUnavailable) {
            try await campus.request { try await $0.fetchAcademicTerms() }
        }
        #expect(try await campus.request { try await $0.fetchStudentNickname() } == "示例昵称")
        let retained = try await campus.request { $0 }
        #expect(retained === client)
    }

    @Test func maintenanceErrorIsPassedThroughWithoutRenewing() async throws {
        // `request` must not classify the maintenance error as an authentication rejection:
        // the original client is reused for the next call instead of starting a renewal.
        let client = try makeClient(protocolClass: AlignmentProtocol.self)
        let container = try ModelContainer(for: WUSTAccount.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let campus = CampusSession(studentID: "test-account", context: container.mainContext, client: client)
        await #expect(throws: WUSTLoginClientError.teachingSessionUnavailable) {
            try await campus.request { _ in throw WUSTLoginClientError.teachingSessionUnavailable }
        }
        let retained = try await campus.request { $0 }
        #expect(retained === client)
    }

    @Test func serviceCookiesStayScopedAndOutOfTeachingRestore() async throws {
        func cookie(_ domain: String) throws -> HTTPCookie {
            try #require(HTTPCookie(properties: [
                .domain: domain, .path: "/", .name: "service", .value: "fixture", .secure: "TRUE"
            ]))
        }
        let services = try ["xg", "portal", "portaltest", "libsys"].map { try cookie($0 + ".wust.edu.cn") }
        let saved = services.compactMap(CampusCookie.init)
        #expect(saved.map(\.serviceSite) == [.secondClass, .campusShuttle, .campusShuttle, .library])
        #expect(try CampusCookie(cookie("other.xg.wust.edu.cn")) == nil)
        #expect(try CampusCookie(cookie("xg.wust.edu.cn.example.org")) == nil)
        let client = try await CampusSession.restoreTeachingSession(
            cookies: cookies().compactMap(CampusCookie.init) + saved, studentID: "test-account", exchangeTicket: false
        ) { _ in try makeClient(protocolClass: AlignmentProtocol.self) }
        let leaked = try await client.withSchoolSession { transport in
            transport.configuration.httpCookieStorage?.cookies?.contains { $0.name == "service" } ?? false
        }
        #expect(!leaked)
    }

    @Test func verifiedReaderSurvivesSchoolClientReplacement() async throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: WUSTAccount.self, configurations: config)
        let context = container.mainContext
        let id = "test-account"
        context.insert(WUSTAccount(studentID: id))
        try context.save()
        let reader = try #require(HTTPCookie(properties: [
            .domain: "libsys.wust.edu.cn", .path: "/", .name: "reader", .value: "fixture", .secure: "TRUE"
        ]))
        let original = try makeClient(protocolClass: AlignmentProtocol.self)
        _ = try await original.adoptUndergraduateWebSession(cookies() + [reader])
        let first = CampusSession(studentID: id, context: context, client: original)
        let stats = try await first.libraryRequest { try await $0.ensureLibrarySession() }
        #expect(stats.loanCount == 2)

        let renewed = try makeClient(protocolClass: AlignmentProtocol.self)
        _ = try await renewed.adoptUndergraduateWebSession(cookies())
        let reopened = CampusSession(studentID: id, context: ModelContext(container), client: renewed)
        #expect(reopened.offerLibraryLoginOnce())
        #expect(!reopened.offerLibraryLoginOnce())
        let restored = try await reopened.libraryRequest { try await $0.ensureLibrarySession() }
        #expect(restored.loanCount == 2)
        reopened.close()
        #expect(try WUSTAccount.cachedSession(studentID: id, in: ModelContext(container)).isEmpty)
    }

    @Test func chaoxingRenewalDoesNotReplaySSOButTasksUseRenewedClient() async throws {
        let original = try makeClient(protocolClass: ChaoxingLoginFormProtocol.self)
        let renewed = try makeClient(protocolClass: ChaoxingLoginFormProtocol.self)
        let sites = SchoolSiteSessions(username: "test-account")
        defer { sites.close() }
        try await CampusSession.prepareChaoxing(using: original, sites: sites) { destination in
            #expect(destination == .chaoxing)
            return renewed
        }
        #expect(sites.client(for: .chaoxing) === renewed)
        let tasks = try await sites.read(.chaoxing, using: original, authenticate: { _ in
            Issue.record("A second login was attempted")
            throw ChaoxingInboxError.loginForm
        }) { client in
            #expect(client === renewed)
            return try await client.fetchChaoxingCourseTasks()
        }
        #expect(tasks.missingLists.isEmpty)
    }

    @Test func chaoxingRestoresSyncedSessionWithoutGrantButNeverRenewsOrOverridesRevocation() async throws {
        let id = UUID().uuidString
        let access = SchoolLearningAccess(platform: .chaoxing, studentID: id)
        let store: LearningSessionStore<[ChaoxingCookie]> = access.sessions()
        let container = try ModelContainer(for: WUSTAccount.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SyncedChaoxingProtocol.self]
        let client = try WUSTLoginClient(username: id, sessionConfiguration: config, allowsIPv6: true)
        _ = try await client.adoptUndergraduateWebSession(cookies())
        let campus = CampusSession(studentID: id, context: container.mainContext, client: client)
        defer {
            campus.close()
            try? store.sync.setEnabled(false)
            try? store.sync.removeCloudItems()
            _ = store.deleteSnapshot()
            access.allowsAutomaticLogin = false
        }
        try store.sync.setEnabled(true)
        campus.prepareLearningSessions()
        #expect(!campus.chaoxingBusy)
        let uid = try #require(HTTPCookie(properties: [.domain: ".chaoxing.com", .path: "/",
            .name: "_uid", .value: "fixture", .secure: "TRUE"]))
        try store.save([try #require(ChaoxingCookie(uid))])
        campus.reloadLearningSync()
        while campus.chaoxingBusy { await Task.yield() }
        #expect(campus.chaoxingReady)
        let restoredUID = try await client.withSchoolSession { transport in
            transport.configuration.httpCookieStorage?.cookies?.contains {
                $0.name == "_uid" && $0.value == "fixture"
            } == true
        }
        #expect(restoredUID)
        #expect(!access.allowsAutomaticLogin)
        try access.setPermission(false)
        campus.reloadLearningSync()
        #expect(!campus.chaoxingReady)
        #expect(!campus.chaoxingBusy)
        #expect(try store.snapshot() != nil)
    }

    @Test func chaoxingRequiresLocalSignInThenRestoresUntilDisconnected() async throws {
        let id = UUID().uuidString
        let access = SchoolLearningAccess(platform: .chaoxing, studentID: id)
        defer { access.allowsAutomaticLogin = false }
        let container = try ModelContainer(for: WUSTAccount.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        func open() throws -> CampusSession {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [AlignmentProtocol.self]
            let client = try WUSTLoginClient(username: id, sessionConfiguration: configuration, allowsIPv6: true)
            let campus = CampusSession(studentID: id, context: container.mainContext, client: client)
            campus.prepareLearningSessions()
            return campus
        }
        let first = try open()
        #expect(!first.chaoxingBusy)
        #expect(!first.isLearningSignedIn(.chaoxing))
        #expect(!first.isLearningSignedIn(.weLearn))
        #expect(!first.isLearningSignedIn(.zhihuishu))
        first.connectChaoxing(manual: true)
        while first.chaoxingBusy { await Task.yield() }
        #expect(first.isLearningSignedIn(.chaoxing))
        #expect(access.allowsAutomaticLogin)
        #expect(!SchoolLearningAccess(platform: .chaoxing, studentID: UUID().uuidString).allowsAutomaticLogin)
        first.close()
        let reopened = try open()
        while reopened.chaoxingBusy { await Task.yield() }
        #expect(reopened.isLearningSignedIn(.chaoxing))
        await reopened.cache.write([ChaoxingCourseTask](), key: ChaoxingTaskStore.key, query: true)
        reopened.disconnectChaoxing()
        while reopened.chaoxingBusy { await Task.yield() }
        #expect(!reopened.isLearningSignedIn(.chaoxing))
        #expect(!access.allowsAutomaticLogin)
        #expect(await reopened.chaoxingTasks.cached() == nil)
        reopened.close()
        let last = try open()
        #expect(!last.chaoxingBusy)
        last.close()
    }

    @Test func noticeUsesCurrentSchoolSessionOnFirstRequest() async throws {
        let client = try makeClient(protocolClass: AlignmentProtocol.self)
        _ = try await client.adoptUndergraduateWebSession(cookies())
        let container = try ModelContainer(for: WUSTAccount.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let campus = CampusSession(studentID: "test-account", context: container.mainContext, client: client)
        let reader = NoticeReader.school(campus)
        let url = NoticeSource.campus.listURL
        let school = try await client.withSchoolSession { $0 }
        let result = try await reader.read(url) { $0 === school }
        #expect(result)
        await #expect {
            try await reader.read(url) { transport in
                #expect(transport === school)
                throw NoticeError.bodyNotFound
            }
        } throws: { ($0 as? WUSTFailure)?.code == .missing }
        let other = CampusSession(studentID: "other", context: container.mainContext, client: client)
        await #expect(throws: WUSTLoginClientError.studentIDMismatch) {
            try await NoticeReader.school(other).read(url) { _ in throw NoticeError.authenticationRequired }
        }
        campus.close()
        await #expect(throws: CancellationError.self) {
            try await reader.read(url) { _ in throw NoticeError.authenticationRequired }
        }
    }

    @Test func noticeAuthenticationRenewsOnceAndReplaysWithNewOwner() async throws {
        let original = try makeClient(protocolClass: AlignmentProtocol.self)
        let renewed = try makeClient(protocolClass: AlignmentProtocol.self)
        _ = try await original.adoptUndergraduateWebSession(cookies())
        _ = try await renewed.adoptUndergraduateWebSession(cookies())
        let first = try await original.withSchoolSession { $0 }
        let second = try await renewed.withSchoolSession { $0 }
        let sites = SchoolSiteSessions(username: "test-account")
        defer { sites.close() }

        let result = try await sites.read(.campusNotices, using: original, authenticate: { destination in
            #expect(destination == .campusNotices)
            return renewed
        }) { owner in
            try await owner.withSchoolSession { transport in
                if transport === first { throw NoticeError.authenticationRequired }
                return transport === second
            }
        }
        #expect(result)
        #expect(sites.client(for: .campusNotices) === renewed)
        await #expect {
            try await sites.read(.campusNotices, using: original, authenticate: { _ in
                Issue.record("Notice rejection must not start a second credential attempt")
                return original
            }) { owner in
                try await owner.withSchoolSession { _ in
                    throw NoticeError.authenticationRequired
                }
            }
        } throws: { ($0 as? WUSTFailure)?.code == .expired }
    }

    @Test func noticeTransportErrorsNeverRequestCredentials() async throws {
        let client = try makeClient(protocolClass: AlignmentProtocol.self)
        _ = try await client.adoptUndergraduateWebSession(cookies())
        let sites = SchoolSiteSessions(username: "test-account")
        defer { sites.close() }
        for error in [NoticeError.bodyNotFound, .unexpectedStatusCode(403), .invalidDocument] {
            await #expect {
                try await sites.read(.campusNotices, using: client, authenticate: { _ in
                    Issue.record("A non-authentication error tried to renew the school session")
                    return client
                }) { owner in
                    try await owner.withSchoolSession { _ in throw error }
                }
            } throws: { ($0 as? WUSTFailure)?.reason == WUSTOperation.notice.failure(for: error).reason }
        }
    }

    @Test func demoNoticesAndUntrustedLinksDoNotUseSchoolSession() async throws {
        let demo = NoticeReader.demo
        let url = NoticeSource.campus.listURL
        let isPublic = try await demo.read(url) { $0 === URLSession.shared }
        #expect(isPublic)
        await #expect(throws: NoticeError.authenticationRequired) {
            try await demo.read(url) { _ in throw NoticeError.authenticationRequired }
        }
        let container = try ModelContainer(for: WUSTAccount.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let campus = CampusSession(studentID: "test-account", context: container.mainContext)
        campus.close()
        for link in ["http://www.wust.edu.cn/", "https://other.wust.edu.cn/", "https://www.wust.edu.cn:8443/"] {
            let target = try #require(URL(string: link))
            await #expect(throws: NoticeError.unsupportedURL) {
                try await NoticeReader.school(campus).read(target) { _ in throw NoticeError.authenticationRequired }
            }
        }
    }

    private func makeClient(protocolClass: URLProtocol.Type) throws -> WUSTLoginClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [protocolClass]
        return try WUSTLoginClient(username: "test-account", sessionConfiguration: configuration, allowsIPv6: true)
    }

    private func cookies() throws -> [HTTPCookie] {
        [try #require(HTTPCookie(properties: [.domain: "bkjx.wust.edu.cn", .path: "/jsxsd/",
            .name: "JSESSIONID", .value: "fixture-teaching", .secure: "TRUE"])),
         try #require(HTTPCookie(properties: [.domain: "auth.wust.edu.cn", .path: "/",
            .name: "synthetic-sso", .value: "fixture-school", .secure: "TRUE"]))]
    }
}

nonisolated private class AlignmentProtocol: URLProtocol, @unchecked Sendable {
    /// Teaching check status. `200` = teaching available, `503` = maintenance.
    class var teachingStatus: Int { 200 }
    class var returnedStudentID: String { "test-account" }
    /// Whether the personal centre independently confirms the school session.
    class var confirmsSchoolSession: Bool { true }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        let body: String
        var status = 200
        switch url.path {
        case "/cassso/whkjdx": body = "ok"
        case "/meta-local/opac/users/stats":
            guard url.host == "libsys.wust.edu.cn", request.value(forHTTPHeaderField: "Cookie") == "reader=fixture" else {
                client?.urlProtocol(self, didFailWithError: URLError(.userAuthenticationRequired))
                return
            }
            body = #"{"loanCount":2}"#
        case "/jsxsd/framework/blankPage.jsp": body = ""; status = Self.teachingStatus
        case "/jsxsd/grxx/xsxx":
            let rows = [
                ["姓名", "测试同学", "性别", "示例"],
                ["院系：示例院系", "专业：示例专业", "班级：示例班级", "学号：\(Self.returnedStudentID)"],
                ["出生日期", "示例日期", "籍贯", "示例地"],
                ["民族", "示例", "身份证编号", "fixture"]
            ]
            body = "<table id='xjkpTable'><tbody>" + rows.map {
                "<tr>" + $0.map { "<td>" + $0 + "</td>" }.joined() + "</tr>"
            }.joined() + "</tbody></table>"
        case "/personalInfo/personalMobile/index.html": body = "<html>personal center</html>"
        case "/personalInfo/personalInfo/mobile/queryPersonalInfo":
            body = #"{"code":"0","data":{"nickName":"示例昵称"}}"#
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        if url.path.hasPrefix("/personalInfo"), !Self.confirmsSchoolSession {
            // Redirect to the login page: the school session is not confirmed.
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil,
                                           headerFields: ["Location": "https://auth.wust.edu.cn/authserver/login"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

nonisolated private final class ExchangeProtocol: AlignmentProtocol, @unchecked Sendable {
    override func startLoading() {
        guard request.url?.path == "/authserver/login" else { return super.startLoading() }
        #expect(request.url?.query?.contains("bkjx.wust.edu.cn") == true)
        let landing = URL(string: "https://bkjx.wust.edu.cn/jsxsd/")!
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: landing, statusCode: 200, httpVersion: nil,
                                                              headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("teaching service".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

nonisolated private class MaintenanceAlignmentProtocol: AlignmentProtocol, @unchecked Sendable {
    override class var teachingStatus: Int { 503 }
}

nonisolated private final class SyncedChaoxingProtocol: MaintenanceAlignmentProtocol, @unchecked Sendable {
    override func startLoading() {
        guard let url = request.url, url.host?.hasSuffix(".chaoxing.com") == true else {
            super.startLoading()
            return
        }
        #expect(url.path == "/mooc2-ans/visit/courselistdata")
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("暂无课程".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

nonisolated private final class UnconfirmedSchoolProtocol: MaintenanceAlignmentProtocol, @unchecked Sendable {
    override class var confirmsSchoolSession: Bool { false }
}

/// The SSO entry always requires campus login even when the course session works.
nonisolated private final class ChaoxingLoginFormProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url else { return }
        let entry = url.path == "/cassso/whkjdx"
        let destination = entry ? URL(string: "https://auth.wust.edu.cn/authserver/login")! : url
        if !entry { #expect(url.path == "/mooc2-ans/visit/courselistdata") }
        let body = entry ? "<form id='pwdFromId'></form>" : "暂无课程"
        let response = HTTPURLResponse(url: destination, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// All network requests are intercepted, including a fresh credential attempt.
/// Count CAS exchanges separately from starting a new password login.
@MainActor
@Suite(.serialized)
struct CampusSSOTests {
    private let defaultsName = "CampusSSOTests." + UUID().uuidString
    private let container: ModelContainer
    private let id = "test-account"

    init() throws {
        container = try ModelContainer(for: WUSTAccount.self, configurations:
            ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        AccountRecoveryProtocol.state.withLock { $0 = .init() }
    }

    private func cookie(_ name: String, host: String, path: String = "/") throws -> CampusCookie {
        try #require(HTTPCookie(properties: [
            .name: name, .value: "fixture", .domain: host, .path: path, .secure: "TRUE"
        ]).flatMap(CampusCookie.init))
    }

    private func reopen(_ cookies: [CampusCookie]) throws -> CampusSession {
        let context = container.mainContext
        _ = try WUSTAccount.recordLogin(profile: StudentProfile(studentID: id), password: "fixture-only", in: context)
        try WUSTAccount.cacheSessionSnapshot(.init(campus: cookies, loginUserAgent: "SavedAgent"), studentID: id, in: context)
        let defaults = try #require(UserDefaults(suiteName: defaultsName))
        return CampusSession(studentID: id, context: ModelContext(container), recoveryDefaults: defaults) { account, _ in
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [AccountRecoveryProtocol.self]
            return try WUSTLoginClient(username: account, sessionConfiguration: configuration,
                                       allowsIPv6: true, reuseTeachingReads: true, requireMatchingStudentID: true,
                                       otpSecretStore: InMemoryOTPSecretStore())
        }
    }

    @Test func cooldownIsAccountScopedAndDoesNotSlideOnBlockedReads() throws {
        defer { UserDefaults.standard.removePersistentDomain(forName: defaultsName) }
        let defaults = try #require(UserDefaults(suiteName: defaultsName))
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        try SilentLoginCooldown(studentID: id, defaults: defaults).reserve(now: start)
        try SilentLoginCooldown(studentID: "another", defaults: defaults).reserve(now: start)
        let reopened = SilentLoginCooldown(studentID: id, defaults: defaults)
        #expect(throws: SilentLoginCooldown.Paused.self) {
            try reopened.reserve(now: start.addingTimeInterval(299))
        }
        try reopened.reserve(now: start.addingTimeInterval(300))
    }

    @Test func reconnectCannotSubmitOrConsumeLoginBudget() async throws {
        AccountRecoveryProtocol.state.withLock { $0.expired = true }
        let campus = try reopen([cookie("CASTGC", host: "auth.wust.edu.cn", path: "/authserver")])
        defer { campus.close(); UserDefaults.standard.removePersistentDomain(forName: defaultsName) }
        for connected in [true, false, false, true, true] {
            campus.updatePreloadPath(connected: connected, constrained: false, weakLink: false)
        }
        #expect(campus.toolReconnectID == 1)
        await CampusSession.$isReconnectRead.withValue(true) {
            do { try await campus.checkForegroundSession(); Issue.record("Expired CAS accepted") }
            catch { #expect(campusReadCancelled(error)) }
        }
        #expect(AccountRecoveryProtocol.state.withLock { $0.logins } == 0)
        _ = try? await campus.checkForegroundSession()
        #expect(AccountRecoveryProtocol.state.withLock { $0.logins } == 1)
    }

    @Test func confirmationCannotStartCredentialRecovery() async throws {
        let campus = try reopen([cookie("CASTGC", host: "auth.wust.edu.cn", path: "/authserver")])
        defer { campus.close() }
        await #expect(throws: WUSTLoginClientError.notAuthenticated) {
            try await campus.request(replay: .existingOnly) { _ in Issue.record("Unexpected confirmation") }
        }
        #expect(AccountRecoveryProtocol.state.withLock { $0.paths.isEmpty && $0.logins == 0 })
    }

    @Test func interruptedLoginDoesNotRepeatAfterRestartOrManualRefresh() async throws {
        defer { UserDefaults.standard.removePersistentDomain(forName: defaultsName) }
        AccountRecoveryProtocol.state.withLock { $0.expired = true }
        let saved = [try cookie("CASTGC", host: "auth.wust.edu.cn", path: "/authserver")]
        let first = try reopen(saved)
        try? await first.checkForegroundSession()
        first.close()
        #expect(AccountRecoveryProtocol.state.withLock { $0.logins } == 1)
        let second = try reopen(saved)
        defer { second.close() }
        second.retryFailedRecovery()
        await #expect(throws: SilentLoginCooldown.Paused.self) {
            try await second.checkForegroundSession()
        }
        #expect(AccountRecoveryProtocol.state.withLock { $0.logins } == 1)
    }

    @Test func loginCommitsTheSessionBeforeForegroundRefreshAndOnlyRealSwitchClearsIt() async throws {
        let context = container.mainContext
        let previous = CampusSession(studentID: id, context: context)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AccountRecoveryProtocol.self]
        let client = try WUSTLoginClient(username: id, sessionConfiguration: configuration, allowsIPv6: true,
                                         reuseTeachingReads: true, requireMatchingStudentID: true)
        let saved = try [cookie("JSESSIONID", host: "bkjx.wust.edu.cn", path: "/jsxsd/"),
                         cookie("CASTGC", host: "auth.wust.edu.cn", path: "/authserver")]
        _ = try await client.adoptUndergraduateWebSession(saved.compactMap { $0.restore(at: .now) },
                                                          loginUserAgent: "SavedAgent")
        let attempt = LoginCoordinator.Attempt(client: client, password: nil, studentID: id, allowPasswordless: true)
        guard case .success = await LoginCoordinator().finish(attempt, context: context).0 else {
            Issue.record("Could not commit the verified account")
            return
        }
        previous.close(replacingSameAccount: true)
        previous.close()
        let stored = try WUSTAccount.sessionSnapshot(studentID: id, in: ModelContext(container))
        #expect(stored.loginUserAgent == "SavedAgent")
        #expect(stored.campus.contains { $0.name == "CASTGC" })
        let other = StudentProfile(studentID: UUID().uuidString)
        #expect(throws: WUSTAccount.LoginError.passwordRequired) {
            _ = try WUSTAccount.recordLogin(profile: other, password: nil, in: context)
        }
        #expect(try WUSTAccount.sessionSnapshot(studentID: id, in: ModelContext(container)) == stored)
        _ = try WUSTAccount.recordLogin(profile: other, password: nil, allowPasswordless: true, in: context)
        #expect(try WUSTAccount.cachedSession(studentID: id, in: ModelContext(container)).isEmpty)
    }

    @Test func securitySettingsShareTheExistingAccountWithoutSubmittingCredentials() async throws {
        AccountRecoveryProtocol.state.withLock { $0.personalAvailable = true }
        let campus = try reopen([cookie("JSESSIONID", host: "bkjx.wust.edu.cn", path: "/jsxsd/"),
                                 cookie("CASTGC", host: "auth.wust.edu.cn", path: "/authserver")])
        defer { campus.close() }
        let school = try await campus.request { $0 }
        for binding in [false, true] {
            let owner = try await campus.securitySession(for: id, bindingToken: binding) { _ in
                Issue.record("Existing school session unexpectedly requested verification")
            }
            #expect(owner === school)
        }
        await #expect(throws: WUSTLoginClientError.studentIDMismatch) {
            try await campus.securitySession(for: "other") { _ in Issue.record("Cross-account challenge") }
        }
        let state = AccountRecoveryProtocol.state.withLock { $0 }
        #expect(state.tickets == 0)
        #expect(state.logins == 0)
    }

    @Test(arguments: [false, true])
    func verifiedWrongIdentityDiscardsOnlyTheRejectedSession(cold: Bool) async throws {
        let campus = try reopen([cookie("JSESSIONID", host: "bkjx.wust.edu.cn", path: "/jsxsd/"),
                                 cookie("CASTGC", host: "auth.wust.edu.cn", path: "/authserver")])
        defer { campus.close() }
        if !cold {
            let verified = try await campus.request { $0 }
            await #expect(throws: WUSTLoginClientError.studentIDMismatch) {
                try await campus.request { _ -> Bool in throw WUSTLoginClientError.studentIDMismatch }
            }
            #expect(try await campus.request { $0 } === verified)
            #expect(try !WUSTAccount.cachedSession(studentID: id, in: ModelContext(container)).isEmpty)
        }
        AccountRecoveryProtocol.state.withLock {
            $0.personalAvailable = true
            $0.wrongIdentity = true
        }
        await #expect(throws: WUSTLoginClientError.studentIDMismatch) {
            _ = try await campus.refreshDisplayProfile()
        }
        #expect(try WUSTAccount.cachedSession(studentID: id, in: ModelContext(container)).isEmpty)
        #expect(AccountRecoveryProtocol.state.withLock { $0.logins } == 0)
    }

    @Test func emptyLibraryPageCannotContradictReaderCount() async throws {
        let campus = try reopen([cookie("reader", host: "libsys.wust.edu.cn")])
        defer { campus.close() }
        await #expect(throws: LibraryError.invalidPayload) {
            try await campus.currentLoans(page: 1)
        }
        let state = AccountRecoveryProtocol.state.withLock { $0 }
        #expect(state.paths == ["/meta-local/opac/users/loans", "/meta-local/opac/users/stats"])
        #expect(state.logins == 0 && state.tickets == 0)
    }

    @Test func coldReaderUsesOnlySavedServiceCookies() async throws {
        let campus = try reopen([cookie("reader", host: "libsys.wust.edu.cn")])
        defer { campus.close() }
        let result = try await campus.libraryRequest { try await $0.ensureLibrarySession() }
        #expect(result.loanCount == 2)
        #expect(AccountRecoveryProtocol.state.withLock { $0.paths } == ["/meta-local/opac/users/stats"])
    }

    @Test func scheduledForegroundProbeReusesActiveClient() async throws {
        let campus = try reopen([cookie("JSESSIONID", host: "bkjx.wust.edu.cn", path: "/jsxsd/")])
        defer { campus.close() }
        let before = try await campus.request { $0 }
        // Directly run the same check as the foreground timer after its deadline.
        try await campus.checkForegroundSession()
        let after = try await campus.request { $0 }
        #expect(before === after)
        let state = AccountRecoveryProtocol.state.withLock { $0 }
        #expect(state.tickets == 0 && state.logins == 0)
    }

    @Test func foregroundDoesNotRevalidateActiveSession() async throws {
        let campus = try reopen([cookie("JSESSIONID", host: "bkjx.wust.edu.cn", path: "/jsxsd/")])
        defer { campus.close() }
        _ = try await campus.request { $0 }
        let before = AccountRecoveryProtocol.state.withLock { $0.paths.count }
        let task = Task { await campus.maintainWhileActive() }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        await task.value
        let state = AccountRecoveryProtocol.state.withLock { $0 }
        #expect(state.paths.count == before)
        #expect(state.logins == 0)
        print("Fixture foreground additionalHTTP=\(state.paths.count - before) login=\(state.logins)")
    }

    @Test func restartedPagesShareTeachingAndExchangeOnlyTheRejectedSite() async throws {
        let campus = try reopen([cookie("JSESSIONID", host: "bkjx.wust.edu.cn", path: "/jsxsd/"),
                                 cookie("CASTGC", host: "auth.wust.edu.cn", path: "/authserver")])
        defer { campus.close() }
        let teaching = Task { try await campus.request { $0 } }
        @MainActor func readNotice() async throws -> Bool {
            try await campus.readNotice(at: NoticeSource.campus.listURL) { transport in
                let cas = URL(string: "https://auth.wust.edu.cn/authserver/login")!
                let jar = transport.configuration.httpCookieStorage?.cookies(for: cas) ?? []
                #expect(jar.contains { $0.name == "CASTGC" && $0.value == "fixture" })
                guard AccountRecoveryProtocol.state.withLock({ $0.noticeReady }) else {
                    throw NoticeError.authenticationRequired
                }
                return true
            }
        }
        let left = Task { try await readNotice() }
        let right = Task { try await readNotice() }
        let first = try await teaching.value
        let results = try await [left.value, right.value]
        #expect(results == [true, true])
        #expect(try await campus.request { $0 } === first)
        #expect(try WUSTAccount.sessionSnapshot(studentID: id, in: container.mainContext).loginUserAgent == "SavedAgent")
        let state = AccountRecoveryProtocol.state.withLock { $0 }
        print("Fixture restart HTTP=\(state.paths.count) tickets=\(state.tickets) login=\(state.logins)")
        #expect(state.paths.filter { $0 == "/jsxsd/framework/blankPage.jsp" }.count == 1)
        #expect(state.tickets == 1)
        #expect(state.logins == 0)
    }

    @Test(arguments: [false, true])
    func concurrentRecoveryOnlyStartsLoginAfterConfirmedCASExpiry(expired: Bool) async throws {
        AccountRecoveryProtocol.state.withLock { $0.expired = expired }
        let campus = try reopen([cookie("CASTGC", host: "auth.wust.edu.cn", path: "/authserver")])
        defer { campus.close() }
        @MainActor func read() async -> Bool {
            do { try await campus.checkForegroundSession(); return true }
            catch { return false }
        }
        let first = Task { await read() }
        let second = Task { await read() }
        let results = await [first.value, second.value]
        // No real login is ever sent. The fixture stops at the first form request.
        #expect(results == [false, false])
        let state = AccountRecoveryProtocol.state.withLock { $0 }
        #expect(state.tickets == 2)
        print("Fixture concurrent expired=\(expired) HTTP=\(state.paths.count) tickets=\(state.tickets) login=\(state.logins)")
        #expect(state.logins == (expired ? 1 : 0))
    }

    enum ShuttleCAS: Sendable { case unavailable, expired, otherCookie, accepted }

    @Test(arguments: [ShuttleCAS.unavailable, .expired, .otherCookie, .accepted])
    func shuttleRejectionNeedsIndependentCASConfirmation(scenario: ShuttleCAS) async throws {
        AccountRecoveryProtocol.state.withLock {
            $0.expired = scenario == .expired
            $0.personalAvailable = scenario == .accepted
        }
        let name = scenario == .otherCookie ? "other-sso" : "CASTGC"
        let campus = try reopen([cookie("JSESSIONID", host: "bkjx.wust.edu.cn", path: "/jsxsd/"),
                                 cookie(name, host: "auth.wust.edu.cn", path: "/authserver")])
        defer { campus.close() }
        let owner = try await campus.request { $0 }
        // Both portals reject the reader. Only a newly verified CAS client
        // may request a second ticket. No actual credential is ever submitted.
        do {
            _ = try await campus.fetchShuttleSchedule()
            Issue.record("The portal fixture never serves a timetable")
        } catch {
            let state = AccountRecoveryProtocol.state.withLock { $0 }
            #expect(state.shuttleTickets == (scenario == .accepted ? 2 : 1))
            #expect(state.independentChecks == 1)
            #expect(state.logins == (scenario == .expired ? 1 : 0))
        }
        #expect(try await campus.request { $0 } === owner)
    }

    @Test func distinctRejectedSitesShareOneFailedCredentialAttempt() async throws {
        AccountRecoveryProtocol.state.withLock { $0.expired = true }
        let campus = try reopen([cookie("JSESSIONID", host: "bkjx.wust.edu.cn", path: "/jsxsd/"),
                                 cookie("CASTGC", host: "auth.wust.edu.cn", path: "/authserver"),
                                 cookie("reader", host: "libsys.wust.edu.cn")])
        defer { campus.close() }
        let original = try await campus.request { $0 }
        let notices = Task {
            try? await campus.readNotice(at: NoticeSource.campus.listURL) { _ -> Bool in
                throw NoticeError.authenticationRequired
            }
        }
        let library = Task {
            try? await campus.libraryRequest { _ -> Bool in throw LibraryError.ssoFailed(.loginForm) }
        }
        let values = await [notices.value, library.value]
        #expect(values == [nil, nil])
        #expect(AccountRecoveryProtocol.state.withLock { $0.logins } == 1)
        #expect(try await campus.request { $0 } === original)
    }

    @Test func accountSwitchDiscardsAResultThatArrivesAfterClose() async throws {
        let campus = try reopen([cookie("JSESSIONID", host: "bkjx.wust.edu.cn", path: "/jsxsd/")])
        let (started, signal) = AsyncStream<Void>.makeStream()
        AccountRecoveryProtocol.state.withLock { $0.onRead = { signal.finish() } }
        let request = Task {
            defer { signal.finish() }
            return try await campus.request { $0 }
        }
        for await _ in started {}
        campus.close()
        await #expect(throws: CancellationError.self) { try await request.value }
        #expect(try WUSTAccount.cachedSession(studentID: id, in: ModelContext(container)).isEmpty)
        #expect(AccountRecoveryProtocol.state.withLock { $0.logins } == 0)
    }
}

nonisolated private final class AccountRecoveryProtocol: AlignmentProtocol, @unchecked Sendable {
    struct State: Sendable {
        var expired = false
        var shuttleTickets = 0
        var independentChecks = 0
        var noticeReady = false
        var personalAvailable = false
        var wrongIdentity = false
        var tickets = 0
        var logins = 0
        var paths: [String] = []
        var onRead: (@Sendable () -> Void)?
    }
    static let state = Mutex(State())
    override class var returnedStudentID: String {
        state.withLock { $0.wrongIdentity ? "other-account" : "test-account" }
    }

    override func startLoading() {
        guard let url = request.url else { return }
        let state = Self.state.withLock { $0.paths.append(url.path); return $0 }
        if url.path == "/jsxsd/framework/blankPage.jsp", let onRead = state.onRead {
            onRead()
            Thread.sleep(forTimeInterval: 0.03)
        }
        func respond(_ url: URL, _ body: String, status: Int = 200) {
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        if url.path == "/meta-local/opac/users/loans" { return respond(url, "[]") }
        if url.host == "portal.wust.edu.cn" || url.host == "portaltest.wust.edu.cn" {
            return respond(url, "", status: 401)
        }
        if url.path == "/personalInfo/personalInfo/mobile/queryPersonalInfo", state.personalAvailable {
            let student = Self.returnedStudentID
            return respond(url, #"{"code":"0","data":{"accountSetting":{"userid":"\#(student)"}}}"#)
        }
        if url.path == "/personalInfo/personalMobile/index.html", !state.personalAvailable {
            return respond(url, #"{"code":"2106040302"}"#)
        }
        guard url.path == "/authserver/login" else { return super.startLoading() }
        #expect(request.httpMethod == "GET")
        // URLProtocol receives the request before URLSession attaches its Cookie
        // header. The restored agent distinguishes ticket GETs from login preparation.
        guard request.value(forHTTPHeaderField: "User-Agent") == "SavedAgent" else {
            Self.state.withLock { $0.logins += 1 }
            return respond(url, "", status: 503)
        }
        Self.state.withLock { $0.tickets += 1 }
        let service = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value ?? ""
        if service.contains("shiro-cas") { Self.state.withLock { $0.shuttleTickets += 1 } }
        if service.contains("personalInfo") {
            Self.state.withLock { $0.independentChecks += 1 }
            if state.personalAvailable {
                return respond(URL(string: "https://auth.wust.edu.cn/personalInfo/personalMobile/index.html")!, "ok")
            }
        }
        if service.contains("www.wust.edu.cn"), !state.expired {
            Thread.sleep(forTimeInterval: 0.02)
            Self.state.withLock { $0.noticeReady = true }
            return respond(URL(string: "https://www.wust.edu.cn/system/resource/code/auth/caslogin.jsp")!, "ok")
        }
        if service.contains("personalInfo") && !state.expired {
            return respond(url, "maintenance", status: 503)
        }
        respond(url, "<form id='pwdFromId'></form>")
    }
}
