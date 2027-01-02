import Foundation
import Observation
import SwiftData
import WebKit
import WUSTFoundation

struct LoginCompletion {
    enum Outcome {
        case success(StudentProfile, Data?)
        case retry
        case passwordRequired(String)
        case failed(Error, saving: Bool)
        case cancelled
    }

    let fetch: () async throws -> StudentProfile
    let cached: (String) throws -> StudentProfile?
    let save: (StudentProfile) async throws -> Data?

    func run(studentID: String?, allowPasswordless: Bool, web: Bool) async -> Outcome {
        var saving = false
        do {
            let profile: StudentProfile
            do {
                profile = try await AppDebug.measure("login.fetchProfile", fetch)
            } catch where WUSTOperation.login.failure(for: error).code == .teachingUnavailable {
                guard !web, let studentID, let existing = try cached(studentID) else { return .retry }
                LoginDiagnostics.event("cachedProfile")
                profile = existing
            } catch where WUSTOperation.teaching.failure(for: error).category == .network && (error as? URLError)?.code != .cancelled {
                guard !web, !allowPasswordless, let studentID, let existing = try cached(studentID) else {
                    throw error
                }
                LoginDiagnostics.event("cachedProfile")
                profile = existing
            }
            try Task.checkCancellation()
            if let studentID, studentID != profile.studentID { throw WUSTLoginClientError.studentIDMismatch }
            saving = true
            do {
                return .success(profile, try await save(profile))
            } catch WUSTAccount.LoginError.passwordRequired {
                guard !web else { throw WUSTAccount.LoginError.passwordRequired }
                return .passwordRequired(profile.studentID)
            }
        } catch is CancellationError {
            return .cancelled
        } catch {
            return .failed(error, saving: saving)
        }
    }
}

@Observable
final class LoginCoordinator {
    struct Attempt {
        let requestID = LoginDiagnostics.requestID
        let client: WUSTLoginClient
        let password: String?
        let studentID: String?
        let allowPasswordless: Bool
        var web = false
    }

    enum Step {
        case authenticated(Attempt)
        case challenge(Attempt, AuthServerReAuthChallenge)
        case incomplete
    }

    func passwordLogin(studentID: String, password: String) async throws -> Step {
        let client = try makeCampusLoginClient(username: studentID)
        let attempt = Attempt(client: client, password: password, studentID: studentID, allowPasswordless: false)
        switch try await client.login(password: password, maxSliderAttempts: 4) {
        case .authenticated:
            return .authenticated(attempt)
        case .codeRequired:
            guard let challenge = await client.pendingReAuthChallenge else { throw WUSTLoginClientError.staleVerification }
            return .challenge(attempt, challenge)
        }
    }

    func passkeyLogin(studentID: String, binding: AuthServerPasskeyBinding) async throws -> Step {
        let client = try makeCampusLoginClient(username: studentID)
        let attempt = Attempt(client: client, password: nil, studentID: studentID, allowPasswordless: true)
        do {
            try await SchoolPasskey.authenticate(binding: binding, studentID: studentID, client: client, mode: .silentExperiment)
            return .authenticated(attempt)
        } catch {
            guard let challenge = await client.pendingReAuthChallenge else { throw error }
            LoginDiagnostics.event("challengeFallback", error: error)
            return .challenge(attempt, challenge)
        }
    }

    func sendSMS(target: String, studentID: String?) async throws -> WUSTLoginClient {
        // A phone number is only a login alias. Bind the school-provided ID after verification.
        let client = try makeCampusLoginClient(username: target, requireMatchingStudentID: studentID != nil)
        _ = try await client.sendLoginSMSCode(to: target)
        return client
    }

    func smsLogin(client: WUSTLoginClient, studentID: String?, code: String) async throws -> Step {
        let attempt = Attempt(client: client, password: nil, studentID: studentID, allowPasswordless: false)
        do {
            let result = try await client.loginWithSMSCode(code)
            return result.isSignedIn ? .authenticated(attempt) : .incomplete
        } catch let failure as WUSTFailure where failure.code == .codeRequired {
            guard let challenge = await client.pendingReAuthChallenge else { throw failure }
            return .challenge(attempt, challenge)
        }
    }

    func webLogin(studentID: String, password: String?, webView: WKWebView) async throws -> Attempt {
        let client = try makeCampusLoginClient(username: studentID)
        guard (try await UndergraduateWebLogin.complete(in: webView, using: client)).isSignedIn else {
            throw WUSTLoginClientError.notAuthenticated
        }
        return Attempt(client: client, password: password, studentID: studentID,
                       allowPasswordless: password == nil, web: true)
    }

    func verify(_ attempt: Attempt, challenge: AuthServerReAuthChallenge, label: String?,
                verified: @escaping () -> Void, cancelled: @escaping () -> Void) {
        verification = SecondaryVerificationModel(client: attempt.client, challenge: challenge, source: .login,
                                                  account: label ?? attempt.studentID) { [weak self] in
            self?.verification = nil
            verified()
        } onCancelled: { [weak self] in
            self?.verification = nil
            cancelled()
        }
    }

    var verification: SecondaryVerificationModel?
    var pending: Attempt?
    private var completing = false
    private var completed = false

    func finish(_ attempt: Attempt, context: ModelContext) async -> (LoginCompletion.Outcome, WUSTLoginClient) {
        var client = attempt.client
        let operation = LoginCompletion(fetch: {
            let profile = StudentProfile(try await attempt.client.fetchStudentInfo())
            if attempt.studentID == nil {
                client = try await AppDebug.measure("login.bindSMS") {
                    try await CampusSession.bindSMSClient(attempt.client, studentID: profile.studentID)
                }
            }
            return profile
        }, cached: {
            try WUSTAccount.cachedProfile(studentID: $0, in: context)
        }, save: { profile in
            guard client.belongs(to: profile.studentID) else { throw WUSTLoginClientError.studentIDMismatch }
            // Commit the verified session with the account. An immediate app exit must
            // not require another login or depend on the first foreground refresh.
            let snapshot = try await WUSTAccount.SessionSnapshot.capture(from: client)
            try Task.checkCancellation()
            return try WUSTAccount.recordLogin(profile: profile, password: attempt.password,
                                               allowPasswordless: attempt.allowPasswordless, session: snapshot, in: context)
        })
        let result = await finish(attempt, operation: operation)
        return (result, client)
    }

    func finish(_ attempt: Attempt, operation: LoginCompletion) async -> LoginCompletion.Outcome {
        guard !completing, !completed else { return .cancelled }
        completing = true
        defer { completing = false }
        let result = await operation.run(studentID: attempt.studentID,
                                         allowPasswordless: attempt.allowPasswordless, web: attempt.web)
        switch result {
        case .success:
            pending = nil
            completed = true
        case .retry:
            pending = attempt
        case .failed(let failure as WUSTFailure, _) where [.accountMismatch, .expired].contains(failure.code):
            pending = nil
        case .failed(WUSTLoginClientError.studentIDMismatch, _), .failed(WUSTLoginClientError.notAuthenticated, _):
            pending = nil
        default: break
        }
        return result
    }
}
