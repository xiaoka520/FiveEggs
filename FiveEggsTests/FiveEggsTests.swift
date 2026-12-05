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
            try await campus.request { _ in throw TimetableError.unexpectedStatusCode(401) }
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

    @Test func libraryRejectionDoesNotDiscardTheTeachingSession() async throws {
        let (campus, client) = try makeCampusSession()
        await #expect(throws: WUSTLoginClientError.notAuthenticated) {
            try await campus.request { _ in throw LibraryError.authenticationRequired }
        }
        let retained = try await campus.request { $0 }
        #expect(retained === client)
    }

    private func makeCampusSession() throws -> (CampusSession, WUSTLoginClient) {
        let studentID = UUID().uuidString
        let client = try WUSTLoginClient(username: studentID, allowsIPv6: true)
        return (CampusSession(studentID: studentID, context: container.mainContext, client: client), client)
    }
}
