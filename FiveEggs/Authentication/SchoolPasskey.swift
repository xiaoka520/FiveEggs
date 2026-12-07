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

    private static func syncKey(_ studentID: String) -> String { "school-passkey-icloud.v1.\(studentID)" }

    static func synchronizationEnabled(studentID: String) -> Bool {
        UserDefaults.standard.object(forKey: syncKey(studentID)) as? Bool ?? true
    }

    private static func synchronizedQuery(_ studentID: String, synchronizing: Bool? = nil) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "top.listfx.FiveEggs.school-binding.synchronized.v1",
         kSecAttrAccount as String: studentID,
         kSecAttrSynchronizable as String: synchronizing ?? synchronizationEnabled(studentID: studentID),
         kSecUseDataProtectionKeychain as String: true]
    }

    private static func synchronizedRecord(studentID: String, synchronizing: Bool? = nil) throws -> Record? {
        var query = synchronizedQuery(studentID, synchronizing: synchronizing)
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
            try saveSynchronizedRecord(data, studentID: studentID, synchronizing: synchronizationEnabled(studentID: studentID))
            UserDefaults.standard.removeObject(forKey: key(studentID))
            return
        }
        UserDefaults.standard.set(try AccountDataVault.seal(data, authenticating: Data(studentID.utf8)),
                                  forKey: key(studentID))
    }

    private static func saveSynchronizedRecord(_ data: Data, studentID: String, synchronizing: Bool) throws {
        let query = synchronizedQuery(studentID, synchronizing: synchronizing)
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = synchronizing
            ? kSecAttrAccessibleAfterFirstUnlock : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        var status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        guard status == errSecSuccess else { throw LocalPasskeyAuthenticator.Failure.storage(status) }
    }

    @MainActor
    static func setSynchronization(_ enabled: Bool, studentID: String) throws {
        let previous = synchronizationEnabled(studentID: studentID)
        guard previous != enabled else { return }
        if let record = try record(studentID: studentID), record.mode == .synchronizedSilent {
            guard let id = record.credentialID else { throw LocalPasskeyAuthenticator.Failure.keyUnavailable }
            let source = LocalPasskeyAuthenticator(verificationMode: .synchronizedSilent, synchronizesCredentials: previous)
            let target = LocalPasskeyAuthenticator(verificationMode: .synchronizedSilent, synchronizesCredentials: enabled)
            let data = try JSONEncoder().encode(record)
            let oldTarget = try synchronizedRecord(studentID: studentID, synchronizing: enabled)
            try source.moveCredential(id: id, toSynchronized: enabled)
            do {
                try saveSynchronizedRecord(data, studentID: studentID, synchronizing: enabled)
                let status = SecItemDelete(synchronizedQuery(studentID, synchronizing: previous) as CFDictionary)
                guard status == errSecSuccess || status == errSecItemNotFound else {
                    throw LocalPasskeyAuthenticator.Failure.storage(status)
                }
            } catch {
                // Restore the original key scope before leaving the preference unchanged.
                try target.moveCredential(id: id, toSynchronized: previous)
                if let oldTarget {
                    try saveSynchronizedRecord(JSONEncoder().encode(oldTarget), studentID: studentID, synchronizing: enabled)
                } else {
                    SecItemDelete(synchronizedQuery(studentID, synchronizing: enabled) as CFDictionary)
                }
                throw error
            }
        }
        UserDefaults.standard.set(enabled, forKey: syncKey(studentID))
    }

    @MainActor
    static func removeLocalCredential(studentID: String) throws {
        LoginBiometrics.setEnabled(false, for: studentID)
        if let record = try record(studentID: studentID) {
            if let id = record.credentialID {
                try LocalPasskeyAuthenticator(verificationMode: (record.mode ?? .system).verificationMode,
                    synchronizesCredentials: synchronizationEnabled(studentID: studentID)).removeCredential(id: id)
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
        var synchronizing = true
        for scope in [false, true] {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "top.listfx.FiveEggs.school-binding.synchronized.v1",
                kSecAttrSynchronizable as String: scope, kSecUseDataProtectionKeychain as String: true,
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
                synchronizing = scope
                break
            } else if status != errSecSuccess && status != errSecItemNotFound {
                throw LocalPasskeyAuthenticator.Failure.storage(status)
            }
        }
        let authenticator = LocalPasskeyAuthenticator(verificationMode: actualMode.verificationMode,
                                                      synchronizesCredentials: synchronizing)
        let result = try await client.loginWithPasskey(binding: binding, applicationName: "FiveEggs", authenticate: { request in
            try await authenticator.assert(request)
        })
        guard result.isSignedIn else { throw WUSTLoginClientError.notAuthenticated }
    }
}
