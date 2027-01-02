//
//  FiveEggsTests.swift
//  FiveEggsTests
//
//  Created by 曹恩铭 on 2026/11/27.
//

import Foundation
import SwiftData
import Testing
import WUSTFoundation
@testable import FiveEggs

@MainActor
struct FiveEggsTests {
    private let container: ModelContainer

    init() throws {
        // Match the app's container. Inside the app host SwiftData otherwise applies CloudKit's
        // "every attribute optional" validation and refuses to open the in-memory store.
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        container = try ModelContainer(for: WUSTAccount.self, configurations: configuration)
    }

    @Test func teachingSessionRejectionRequiresSignInWhenNoCredentialsCanBeRenewed() async throws {
        let (campus, _) = try makeCampusSession()
        await #expect(throws: WUSTLoginClientError.notAuthenticated) {
            try await campus.request(replay: .readOnly) { _ in throw TimetableError.unexpectedStatusCode(401) }
        }
    }

    @Test func networkFailureDoesNotReplaceTheCurrentSession() async throws {
        let (campus, client) = try makeCampusSession()
        await #expect(throws: URLError(.notConnectedToInternet)) {
            try await campus.request { _ in throw URLError(.notConnectedToInternet) }
        }
        let retained = try await campus.request { $0 }
        #expect(retained === client)
    }

    @Test func libraryRejectionDoesNotReplayOrDiscardTheTeachingSession() async throws {
        let (campus, client) = try makeCampusSession()
        _ = await confirmation("Only the initial library read") { attempted in
            await #expect {
                try await campus.libraryRequest { _ in
                    attempted()
                    throw LibraryError.authenticationRequired
                }
            } throws: { ($0 as? WUSTFailure)?.code == .expired }
        }
        let retained = try await campus.request { $0 }
        #expect(retained === client)
    }

    @Test func libraryRejectsAnotherAccountsClientBeforeReading() async throws {
        let other = try WUSTLoginClient(username: UUID().uuidString, allowsIPv6: true)
        let campus = CampusSession(studentID: UUID().uuidString, context: container.mainContext, client: other)
        await #expect(throws: WUSTLoginClientError.studentIDMismatch) {
            try await campus.libraryRequest { _ in Issue.record("Cross-account library read") }
        }
    }

    @Test func frozenAccountBlocksFurtherRequestsEvenAfterRetry() async throws {
        let (campus, _) = try makeCampusSession()
        await #expect(throws: AuthServerCredentialError.accountFrozen) {
            try await campus.request(replay: .readOnly) { _ in throw AuthServerCredentialError.accountFrozen }
        }
        campus.retryFailedRecovery()
        await #expect(throws: AuthServerCredentialError.accountFrozen) {
            try await campus.libraryRequest { _ in Issue.record("Unexpected request after freeze") }
        }
    }

    @Test func requestsWithSideEffectsReturnTheRejectionWithoutReplaying() async throws {
        let (campus, _) = try makeCampusSession()
        var attempts = 0
        await #expect(throws: LibraryError.authenticationRequired) {
            try await campus.request { _ in
                attempts += 1
                throw LibraryError.authenticationRequired
            }
        }
        #expect(attempts == 1)
    }

    @Test func weLearnSurvivesCampusLogoutUntilAnotherRealLoginCommits() throws {
        let context = container.mainContext
        let student = StudentProfile(studentID: UUID().uuidString)
        let other = StudentProfile(studentID: UUID().uuidString)
        let store = LearningSessionStore<String>(service: "welearn", studentID: student.studentID)
        defer { _ = store.deleteSnapshot() }
        _ = try WUSTAccount.recordLogin(profile: student, password: nil, allowPasswordless: true, in: context)
        try store.save("local")
        try WUSTAccount.clearSignIn(studentID: student.studentID, in: context)
        CampusSession(studentID: student.studentID, context: context).close()
        #expect(try store.snapshot() == "local")
        _ = try WUSTAccount.recordLogin(profile: student, password: nil, allowPasswordless: true, in: context)
        #expect(try store.snapshot() == "local")
        #expect(throws: WUSTAccount.LoginError.passwordRequired) {
            _ = try WUSTAccount.recordLogin(profile: other, password: nil, in: context)
        }
        #expect(try store.snapshot() == "local")
        _ = try WUSTAccount.recordLogin(profile: other, password: nil, allowPasswordless: true, in: context)
        #expect(try store.snapshot() == nil)
    }

    @Test func restoredAccountReadsProfileAndOptionalAvatarTogether() throws {
        let context = container.mainContext
        let student = StudentProfile.demo
        _ = try WUSTAccount.recordLogin(profile: student, password: nil, allowPasswordless: true, in: context)
        let account = try #require(context.fetch(FetchDescriptor<WUSTAccount>()).first)
        #expect(account.restoredPresentation().student.name == student.name)
        #expect(account.restoredPresentation().avatar == nil)
        let avatar = Data([1, 2, 3])
        try WUSTAccount.cacheAvatar(avatar, studentID: student.studentID, in: context)
        let restored = account.restoredPresentation()
        #expect(restored.student.name == student.name)
        #expect(restored.avatar == avatar)
        account.studentID = UUID().uuidString
        let mismatched = account.restoredPresentation()
        #expect(mismatched.student.studentID == account.studentID)
        #expect(mismatched.student.name.isEmpty && mismatched.avatar == nil)
    }

    @Test func personalSessionIsSeparateAndLegacyCookiesRemainCampusOnly() throws {
        let context = container.mainContext
        let id = UUID().uuidString
        context.insert(WUSTAccount(studentID: id))
        let teaching = try #require(HTTPCookie(properties: [
            .name: "JSESSIONID", .value: "campus", .domain: "bkjx.wust.edu.cn", .path: "/jsxsd"
        ]).flatMap(CampusCookie.init))
        let personal = try #require(HTTPCookie(properties: [
            .name: "JSESSIONID", .value: "personal", .domain: "auth.wust.edu.cn", .path: "/personalInfo"
        ]).flatMap(CampusCookie.init))
        let legacy = try WUSTAccount.SessionSnapshot.decode(JSONEncoder().encode([teaching]))
        #expect(legacy.campus == [teaching] && legacy.personal.isEmpty)
        try WUSTAccount.cacheSession([teaching], personal: [personal, teaching], studentID: id, in: context)
        let saved = try WUSTAccount.sessionSnapshot(studentID: id, in: ModelContext(container))
        #expect(saved.campus == [teaching] && saved.personal == [personal])
        try WUSTAccount.clearSignIn(studentID: id, in: context)
        let cleared = try WUSTAccount.sessionSnapshot(studentID: id, in: ModelContext(container))
        #expect(cleared.campus.isEmpty && cleared.personal.isEmpty)
    }

    @Test func passwordSurvivesSignOutUntilAnotherAccountSignsIn() throws {
        let student = StudentProfile(studentID: UUID().uuidString)
        let context = container.mainContext
        _ = try WUSTAccount.recordLogin(profile: student, password: nil, allowPasswordless: true, in: context)
        #expect(try !WUSTAccount.hasSavedPassword(studentID: student.studentID, in: context))
        _ = try WUSTAccount.recordLogin(profile: student, password: "test-password", in: context)
        #expect(try WUSTAccount.hasSavedPassword(studentID: student.studentID, in: context))
        #expect(try WUSTAccount.savedPassword(studentID: student.studentID, in: context) == "test-password")
        let cookie = try #require(HTTPCookie(properties: [
            .name: "test", .value: "sample", .domain: "auth.wust.edu.cn", .path: "/"
        ]).flatMap(CampusCookie.init))
        try WUSTAccount.cacheSession([cookie], studentID: student.studentID, in: context)
        try WUSTAccount.clearSignIn(studentID: student.studentID, in: context)
        #expect(try WUSTAccount.cachedSession(studentID: student.studentID, in: context).isEmpty)
        #expect(try WUSTAccount.savedPassword(studentID: student.studentID, in: context) == "test-password")

        _ = try WUSTAccount.recordLogin(profile: student, password: nil, allowPasswordless: true, in: context)
        let other = StudentProfile(studentID: UUID().uuidString)
        #expect(throws: WUSTAccount.LoginError.passwordRequired) {
            _ = try WUSTAccount.recordLogin(profile: other, password: nil, in: context)
        }
        #expect(try WUSTAccount.savedPassword(studentID: student.studentID, in: context) == "test-password")
        _ = try WUSTAccount.recordLogin(profile: other, password: "other-password", in: context)
        #expect(try !WUSTAccount.hasSavedPassword(studentID: student.studentID, in: context))
        #expect(try WUSTAccount.savedPassword(studentID: other.studentID, in: context) == "other-password")
    }

    @Test func nicknameCachePersistsPerAccountAndRestoresWithSession() throws {
        let context = container.mainContext
        let first = UUID().uuidString
        let second = UUID().uuidString
        context.insert(WUSTAccount(studentID: first))
        context.insert(WUSTAccount(studentID: second))
        try context.save()
        #expect(try WUSTAccount.cachedNickname(studentID: first, in: context) == nil)
        try WUSTAccount.cacheNickname("昵称 A", studentID: first, in: context)
        try WUSTAccount.cacheNickname("昵称 B", studentID: second, in: context)
        let reopened = ModelContext(container)
        #expect(try WUSTAccount.cachedNickname(studentID: first, in: reopened) == "昵称 A")
        #expect(try WUSTAccount.cachedNickname(studentID: second, in: reopened) == "昵称 B")
        #expect(CampusSession(studentID: first, context: reopened).nickname == "昵称 A")
        try WUSTAccount.cacheNickname("", studentID: first, in: reopened)
        #expect(CampusSession(studentID: first, context: reopened).nickname == "")
        try WUSTAccount.cacheNickname(nil, studentID: first, in: reopened)
        #expect(CampusSession(studentID: first, context: reopened).nickname == nil)
        #expect(try WUSTAccount.cachedNickname(studentID: second, in: reopened) == "昵称 B")
    }

    private func makeCampusSession() throws -> (CampusSession, WUSTLoginClient) {
        let studentID = UUID().uuidString
        let client = try WUSTLoginClient(username: studentID, allowsIPv6: true)
        return (CampusSession(studentID: studentID, context: container.mainContext, client: client), client)
    }
}
