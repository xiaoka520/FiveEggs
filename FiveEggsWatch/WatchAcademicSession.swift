import Foundation
import Security
import WatchConnectivity
import WUSTFoundation

/// Only WatchSync starts work. The phone snapshot selects one existing synchronized binding.
@MainActor
final class WatchAcademicSession {
    private enum RefreshError: Error { case noValidatedData }

    private struct SavedSession: Codable {
        let cookies: [CampusCookie]
        let agent: String?
    }

    private struct Identity {
        let studentID: String
        let binding: AuthServerPasskeyBinding
        let credential: Data
    }

    private let fingerprint: Data
    private var client: WUSTLoginClient?
    private var store: LearningItem {
        LearningItem(service: "watch.academic.v1", studentID: fingerprint.base64EncodedString(), cloud: false)
    }

    init(fingerprint: Data) { self.fingerprint = fingerprint }

    func revoke() {
        client = nil
        try? store.remove()
    }

    private func identity() throws -> Identity {
        var query = SchoolPasskey.synchronizedQuery("", synchronizing: true)
        query.removeValue(forKey: kSecAttrAccount as String)
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let rows = result as? [[String: Any]] else { throw CancellationError() }
        for row in rows {
            guard let account = row[kSecAttrAccount as String] as? String, !account.isEmpty,
                  let record = try SchoolPasskey.synchronizedRecord(studentID: account, synchronizing: true),
                  record.mode == .synchronizedSilent, !record.userID.isEmpty,
                  let id = record.credentialID, !id.isEmpty,
                  SchoolPasskey.watchFingerprint(studentID: account, id: id) == fingerprint else { continue }
            let authenticator = LocalPasskeyAuthenticator(verificationMode: .synchronizedSilent)
            guard try authenticator.hasSynchronizedCredential(id: id) else { break }
            return Identity(studentID: account, binding: .init(userID: record.userID, deviceID: record.deviceID),
                            credential: id)
        }
        throw CancellationError()
    }

    private func restore(_ saved: SavedSession, on candidate: WUSTLoginClient) async throws -> Bool {
        let live = saved.cookies.filter { $0.restore(at: .now) != nil }
        if live.contains(where: \.isTeachingCookie) {
            do {
                let result = try await candidate.adoptUndergraduateWebSession(
                    live.compactMap { $0.restore(at: .now) }, loginUserAgent: saved.agent)
                if result.isSignedIn { return true }
            } catch let failure as WUSTFailure where failure.code == .expired {
                // A teaching-only rejection must still be checked against CAS.
            }
        }
        try Task.checkCancellation()
        let school = live.filter(\.isSchoolAuthenticationCookie).compactMap { $0.restore(at: .now) }
        guard !school.isEmpty else { return false }
        return try await candidate.restoreSchoolSSOSession(school, loginUserAgent: saved.agent)
    }

    private nonisolated static var canLoginDirectly: Bool {
        let phone = WCSession.default
        return phone.activationState == .activated && !phone.isReachable && !phone.hasContentPending
    }

    private func authenticated(phonePause: Date?) async throws -> WUSTLoginClient {
        let account = try identity()
        if let client {
            if try await client.ensureSession().isSignedIn { return client }
            self.client = nil
        }
        let candidate = try WUSTLoginClient(username: account.studentID, allowsIPv6: true,
                                            reuseTeachingReads: true, requireMatchingStudentID: true,
                                            verifySiteLoginWithProfile: true)
        if let data = try store.read() {
            let saved = try JSONDecoder().decode(SavedSession.self, from: data)
            if try await restore(saved, on: candidate) {
                try Task.checkCancellation()
                client = candidate
                return candidate
            }
        }
        try Task.checkCancellation()
        guard Self.canLoginDirectly else { throw CancellationError() }
        if let phonePause, phonePause > .now { throw SilentLoginCooldown.Paused() }
        try SilentLoginCooldown(studentID: account.studentID).reserve()
        let expected = account.credential
        let result = try await candidate.loginWithPasskey(binding: account.binding, applicationName: "FiveEggs") { request in
            try Task.checkCancellation()
            guard Self.canLoginDirectly, request.allowedCredentialIDs.contains(expected) else { throw CancellationError() }
            let assertion = try await LocalPasskeyAuthenticator(verificationMode: .synchronizedSilent).assert(request)
            try Task.checkCancellation()
            guard Self.canLoginDirectly, assertion.credentialID == expected else { throw CancellationError() }
            return assertion
        }
        try Task.checkCancellation()
        guard result.isSignedIn else { throw WUSTLoginClientError.notAuthenticated }
        client = candidate
        try await save(candidate)
        return candidate
    }

    private func save(_ client: WUSTLoginClient) async throws {
        let agent = await client.schoolLoginUserAgent
        let cookies = try await client.withSchoolSession { session in
            (session.configuration.httpCookieStorage?.cookies ?? []).compactMap(CampusCookie.init)
                .filter { $0.isTeachingCookie || $0.isSchoolAuthenticationCookie }
        }
        try Task.checkCancellation()
        guard !cookies.isEmpty else { return }
        try store.write(JSONEncoder().encode(SavedSession(cookies: cookies, agent: agent)))
    }

    func refresh(_ old: WatchSnapshot.Content, access: WatchSnapshot.AcademicAccess) async throws -> WatchSnapshot.Content {
        guard access.binding == fingerprint else { throw CancellationError() }
        let client = try await authenticated(phonePause: access.loginPausedUntil)
        try Task.checkCancellation()
        var schedule: WatchSnapshot.Schedule?
        var exams: [WatchSnapshot.Exam]?
        do {
            let list = try await client.fetchAcademicTerms()
            if let term = list.terms.first(where: { $0.id == list.selectedTermID }),
               access.termID == nil || term.id == access.termID,
               let campus = TimetableCampus(rawValue: access.campus) {
                let calendar = try await client.fetchTeachingCalendar()
                let timetable = try await client.fetchTimetable(term: term)
                if timetable.term.id == term.id, !timetable.meetings.isEmpty,
                   let fresh = WatchScheduleBuilder.make(meetings: timetable.meetings, calendar: calendar, campus: campus),
                   old.schedule == nil || old.schedule?.firstMonday == fresh.firstMonday {
                    let custom = (old.schedule?.courses ?? []).suffix(access.customCourses)
                    schedule = .init(firstMonday: fresh.firstMonday, totalWeeks: fresh.totalWeeks, courses: fresh.courses + custom)
                }
            }
        } catch { try Task.checkCancellation() }
        try Task.checkCancellation()
        do {
            let options = try await client.fetchExamQueryOptions()
            if let query = WatchScheduleBuilder.examQuery(options) {
                let fresh = try await AcademicResult.confirm(
                    hasRows: { try AcademicResult.hasExams($0, for: query) },
                    previouslyPopulated: { (old.exams?.count ?? 0) > access.customExams },
                    read: { _ in try await client.fetchExamSchedule(query: query) })
                exams = WatchScheduleBuilder.exams(fresh.arrangements) + (old.exams ?? []).suffix(access.customExams)
            }
        } catch { try Task.checkCancellation() }
        try Task.checkCancellation()
        guard schedule != nil || exams != nil else { throw RefreshError.noValidatedData }
        try await save(client)
        return .init(campusStatus: .ready, schedule: schedule ?? old.schedule, exams: exams ?? old.exams,
                     laundrySignedIn: old.laundrySignedIn, washers: old.washers, idleMachines: old.idleMachines)
    }
}
