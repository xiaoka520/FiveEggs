import WUSTFoundation

enum CampusAuthentication {
    /// Call after sign-in for a known account, or restoration of its encrypted cookie cache.
    /// A teaching outage must not invalidate independent school services or force re-login.
    static func checkTeachingAccountIfAvailable(using client: WUSTLoginClient, studentID: String) async throws {
        do {
            guard try await client.fetchStudentInfo().studentID == studentID else {
                throw WUSTLoginClientError.studentIDMismatch
            }
        } catch WUSTLoginClientError.teachingSessionUnavailable {
            // WF independently confirmed school SSO before reporting this state.
        }
    }
}
