import WUSTFoundation

enum CampusAuthentication {
    static func fetchVerifiedStudentInfo(using client: WUSTLoginClient, studentID: String) async throws -> StudentInfo {
        let info = try await client.fetchStudentInfo()
        guard info.studentID == studentID else {
            throw WUSTLoginClientError.studentIDMismatch
        }
        return info
    }

    /// Call after sign-in for a known account, or restoration of its encrypted cookie cache.
    /// A teaching outage must not invalidate independent school services or force re-login.
    static func checkTeachingAccountIfAvailable(using client: WUSTLoginClient, studentID: String) async throws {
        if let verifiedID = await client.verifiedSiteStudentID {
            guard verifiedID == studentID else { throw WUSTLoginClientError.studentIDMismatch }
            return
        }
        do {
            _ = try await fetchVerifiedStudentInfo(using: client, studentID: studentID)
        } catch where WUSTOperation.login.failure(for: error).code == .teachingUnavailable {
            // WF independently confirmed school SSO before reporting this state.
        }
    }
}
