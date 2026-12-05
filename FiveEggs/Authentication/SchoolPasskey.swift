import Foundation
import WUSTFoundation

/// School identifiers are encrypted per account and never included in CloudKit data.
enum SchoolPasskey {
    enum Mode: String, Codable {
        case system, silentExperiment

        var verificationMode: LocalPasskeyAuthenticator.VerificationMode {
            self == .system ? .system : .silentExperiment
        }
    }

    private struct Record: Codable {
        let userID: String
        let deviceID: String
        // Missing on older records: never treat an existing user-presence key as silent.
        let mode: Mode?
        var credentialID: Data?
        // Label shown on the school's device list ("FiveEggs K7M2QX"); missing on older records.
        var label: String?
    }

    private static func key(_ studentID: String) -> String { "school-passkey-binding.v1.\(studentID)" }

    static func binding(studentID: String) throws -> AuthServerPasskeyBinding? {
        guard let record = try record(studentID: studentID) else { return nil }
        return AuthServerPasskeyBinding(userID: record.userID, deviceID: record.deviceID)
    }

    private static func record(studentID: String) throws -> Record? {
        guard let data = UserDefaults.standard.data(forKey: key(studentID)) else { return nil }
        return try JSONDecoder().decode(Record.self, from:
            AccountDataVault.open(data, authenticating: Data(studentID.utf8)))
    }

    static func label(studentID: String) throws -> String? {
        try record(studentID: studentID)?.label
    }

    static func mode(studentID: String) throws -> Mode? {
        guard let record = try record(studentID: studentID) else { return nil }
        return record.mode ?? .system
    }

    static func silentBinding(studentID: String) throws -> AuthServerPasskeyBinding? {
        guard let record = try record(studentID: studentID), record.mode == .silentExperiment else { return nil }
        return AuthServerPasskeyBinding(userID: record.userID, deviceID: record.deviceID)
    }

    static func save(_ binding: AuthServerPasskeyBinding, studentID: String, mode: Mode = .system, credentialID: Data? = nil, label: String? = nil) throws {
        let data = try JSONEncoder().encode(Record(userID: binding.userID, deviceID: binding.deviceID, mode: mode, credentialID: credentialID, label: label))
        UserDefaults.standard.set(try AccountDataVault.seal(data, authenticating: Data(studentID.utf8)),
                                  forKey: key(studentID))
    }

    @MainActor
    static func removeLocalCredential(studentID: String) throws {
        LoginBiometrics.setEnabled(false, for: studentID)
        if let id = try record(studentID: studentID)?.credentialID {
            try LocalPasskeyAuthenticator(verificationMode: .silentExperiment).removeCredential(id: id)
        }
        remove(studentID: studentID)
    }

    static func remove(studentID: String) { UserDefaults.standard.removeObject(forKey: key(studentID)) }

    @MainActor
    static func authenticate(binding: AuthServerPasskeyBinding, client: WUSTLoginClient, mode: Mode = .system) async throws {
        let authenticator = LocalPasskeyAuthenticator(verificationMode: mode.verificationMode)
        let result = try await client.loginWithPasskey(binding: binding, applicationName: "FiveEggs", authenticate: { request in
            try await authenticator.assert(request)
        })
        guard result.isSignedIn else { throw WUSTLoginClientError.notAuthenticated }
    }
}
