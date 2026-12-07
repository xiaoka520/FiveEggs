import Foundation
import Security
import WUSTFoundation

/// Legacy bindings stay device-local. New bindings share the software key’s iCloud Keychain scope.
enum SchoolPasskey {
    enum Mode: String, Codable {
        case system, silentExperiment, synchronizedSilent

        var isSilent: Bool { self != .system }

        var verificationMode: LocalPasskeyAuthenticator.VerificationMode {
            switch self {
            case .system: .system
            case .silentExperiment: .silentExperiment
            case .synchronizedSilent: .synchronizedSilent
            }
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

    private static func synchronizedQuery(_ studentID: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "top.listfx.FiveEggs.school-binding.synchronized.v1",
         kSecAttrAccount as String: studentID,
         kSecAttrSynchronizable as String: true,
         kSecUseDataProtectionKeychain as String: true]
    }

    private static func synchronizedRecord(studentID: String) throws -> Record? {
        var query = synchronizedQuery(studentID)
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw LocalPasskeyAuthenticator.Failure.storage(status)
        }
        let record = try JSONDecoder().decode(Record.self, from: data)
        return record.deviceID.isEmpty ? nil : record
    }

    private static func record(studentID: String) throws -> Record? {
        if let synced = try synchronizedRecord(studentID: studentID) { return synced }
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
        guard let record = try record(studentID: studentID), record.mode?.isSilent == true else { return nil }
        return AuthServerPasskeyBinding(userID: record.userID, deviceID: record.deviceID)
    }

    static func save(_ binding: AuthServerPasskeyBinding, studentID: String, mode: Mode = .system, credentialID: Data? = nil, label: String? = nil) throws {
        let data = try JSONEncoder().encode(Record(userID: binding.userID, deviceID: binding.deviceID, mode: mode, credentialID: credentialID, label: label))
        if mode == .synchronizedSilent {
            var item = synchronizedQuery(studentID)
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            var status = SecItemAdd(item as CFDictionary, nil)
            if status == errSecDuplicateItem {
                status = SecItemUpdate(synchronizedQuery(studentID) as CFDictionary,
                                       [kSecValueData as String: data] as CFDictionary)
            }
            guard status == errSecSuccess else { throw LocalPasskeyAuthenticator.Failure.storage(status) }
            UserDefaults.standard.removeObject(forKey: key(studentID))
            return
        }
        UserDefaults.standard.set(try AccountDataVault.seal(data, authenticating: Data(studentID.utf8)),
                                  forKey: key(studentID))
    }

    @MainActor
    static func removeLocalCredential(studentID: String) throws {
        LoginBiometrics.setEnabled(false, for: studentID)
        if let record = try record(studentID: studentID) {
            if let id = record.credentialID {
                try LocalPasskeyAuthenticator(verificationMode: (record.mode ?? .system).verificationMode).removeCredential(id: id)
            }
            if record.mode == .synchronizedSilent {
                let status = SecItemDelete(synchronizedQuery(studentID) as CFDictionary)
                guard status == errSecSuccess || status == errSecItemNotFound else {
                    throw LocalPasskeyAuthenticator.Failure.storage(status)
                }
            }
        }
        remove(studentID: studentID)
    }

    static func remove(studentID: String) { UserDefaults.standard.removeObject(forKey: key(studentID)) }

    @MainActor
    static func authenticate(binding: AuthServerPasskeyBinding, client: WUSTLoginClient, mode: Mode = .system) async throws {
        var actualMode = mode
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "top.listfx.FiveEggs.school-binding.synchronized.v1",
            kSecAttrSynchronizable as String: true, kSecUseDataProtectionKeychain as String: true,
            kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitAll
        ]
        var items: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &items)
        if status == errSecSuccess, let records = items as? [Data],
           records.contains(where: {
               guard let record = try? JSONDecoder().decode(Record.self, from: $0) else { return false }
               return record.deviceID == binding.deviceID && record.userID == binding.userID
           }) {
            actualMode = .synchronizedSilent
        } else if status != errSecSuccess && status != errSecItemNotFound {
            throw LocalPasskeyAuthenticator.Failure.storage(status)
        }
        let authenticator = LocalPasskeyAuthenticator(verificationMode: actualMode.verificationMode)
        let result = try await client.loginWithPasskey(binding: binding, applicationName: "FiveEggs", authenticate: { request in
            try await authenticator.assert(request)
        })
        guard result.isSignedIn else { throw WUSTLoginClientError.notAuthenticated }
    }
}
