import Foundation
import SwiftData
import Testing
@testable import WUSTFoundation
@testable import FiveEggs

@MainActor
struct CampusAuthenticationTests {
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

    @Test func signedOutIsNeverTreatedAsMaintenance() async throws {
        // No cookies at all: there is no school session WF could confirm.
        let client = try makeClient(protocolClass: MaintenanceAlignmentProtocol.self)
        await #expect(throws: WUSTLoginClientError.notAuthenticated) {
            try await CampusAuthentication.checkTeachingAccountIfAvailable(using: client, studentID: "test-account")
        }
    }

    @Test func teachingOutageWithoutConfirmedSchoolSessionDoesNotBecomeMaintenance() async throws {
        // Teaching is down and the personal centre cannot confirm SSO either. WF must not
        // report `.schoolAuthenticated`, so there is no retained school session to use.
        let client = try makeClient(protocolClass: UnconfirmedSchoolProtocol.self)
        await #expect(throws: (any Error).self) {
            _ = try await client.adoptUndergraduateWebSession(cookies())
        }
        await #expect(throws: WUSTLoginClientError.notAuthenticated) {
            try await client.fetchStudentNickname()
        }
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
    /// Whether the personal centre independently confirms the school session.
    class var confirmsSchoolSession: Bool { true }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        let body: String
        var status = 200
        switch url.path {
        case "/jsxsd/framework/blankPage.jsp": body = ""; status = Self.teachingStatus
        case "/jsxsd/grxx/xsxx":
            var rows = Array(repeating: Array(repeating: "fixture", count: 5), count: 50)
            rows[2] = ["院系：示例院系", "专业：示例专业", "", "班级：示例班级", "学号：test-account"]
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

nonisolated private class MaintenanceAlignmentProtocol: AlignmentProtocol, @unchecked Sendable {
    override class var teachingStatus: Int { 503 }
}

nonisolated private final class UnconfirmedSchoolProtocol: MaintenanceAlignmentProtocol, @unchecked Sendable {
    override class var confirmsSchoolSession: Bool { false }
}
