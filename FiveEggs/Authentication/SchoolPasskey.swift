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

    private struct SyncState: Codable {
        let enabled: Bool
        let migration: Migration?
    }

    private struct Migration: Codable {
        let target: Bool
        let credentialID: Data
    }

    // The settings overview must not resume a pending key migration.
    static func synchronizationPreference(studentID: String) -> Bool? {
        try? syncState(studentID: studentID).enabled
    }

    static func synchronizationEnabled(studentID: String) -> Bool {
        let state = try? syncState(studentID: studentID)
        if let state { return (try? finishMigration(state, studentID: studentID)) ?? state.enabled }
        return legacySynchronization(studentID: studentID)
    }

    private static func legacySynchronization(studentID: String) -> Bool {
        UserDefaults.standard.object(forKey: syncKey(studentID)) as? Bool ?? true
    }

    private static func syncStateQuery(studentID: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "top.listfx.FiveEggs.school-binding.sync-state.v1",
         kSecAttrAccount as String: studentID,
         kSecAttrSynchronizable as String: false,
         kSecUseDataProtectionKeychain as String: true]
    }

    private static func syncState(studentID: String) throws -> SyncState {
        var query = syncStateQuery(studentID: studentID)
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return SyncState(enabled: legacySynchronization(studentID: studentID), migration: nil)
        }
        guard status == errSecSuccess, let data = item as? Data else {
            throw LocalPasskeyAuthenticator.Failure.storage(status)
        }
        return try JSONDecoder().decode(SyncState.self, from: data)
    }

    private static func saveSyncState(_ state: SyncState, studentID: String) throws {
        let query = syncStateQuery(studentID: studentID)
        let data = try JSONEncoder().encode(state)
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        var status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        guard status == errSecSuccess else { throw LocalPasskeyAuthenticator.Failure.storage(status) }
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
        let previous = try finishMigration(syncState(studentID: studentID), studentID: studentID)
        guard previous != enabled else { return }
        if let record = try record(studentID: studentID), record.mode == .synchronizedSilent {
            guard let id = record.credentialID else { throw LocalPasskeyAuthenticator.Failure.keyUnavailable }
            let state = SyncState(enabled: previous, migration: Migration(target: enabled, credentialID: id))
            try saveSyncState(state, studentID: studentID)
            _ = try finishMigration(state, studentID: studentID)
        } else {
            try saveSyncState(SyncState(enabled: enabled, migration: nil), studentID: studentID)
            UserDefaults.standard.set(enabled, forKey: syncKey(studentID))
        }
    }

    private static func finishMigration(_ state: SyncState, studentID: String) throws -> Bool {
        guard let migration = state.migration else { return state.enabled }
        let targetScope = migration.target
        let sourceScope = !targetScope
        let id = migration.credentialID
        if state.enabled != targetScope {
            guard let binding = try synchronizedRecord(studentID: studentID, synchronizing: sourceScope),
                  binding.credentialID == id else {
                try saveSyncState(SyncState(enabled: state.enabled, migration: nil), studentID: studentID)
                throw LocalPasskeyAuthenticator.Failure.keyUnavailable
            }
            let source = LocalPasskeyAuthenticator(verificationMode: .synchronizedSilent, synchronizesCredentials: sourceScope)
            do {
                try source.moveCredential(id: id, toSynchronized: targetScope)
            } catch LocalPasskeyAuthenticator.Failure.keyUnavailable {
                // The previous run may have moved the key before it could commit the binding.
                let target = LocalPasskeyAuthenticator(verificationMode: .synchronizedSilent, synchronizesCredentials: targetScope)
                do {
                    try target.moveCredential(id: id, toSynchronized: sourceScope)
                } catch LocalPasskeyAuthenticator.Failure.keyUnavailable {
                    try saveSyncState(SyncState(enabled: sourceScope, migration: nil), studentID: studentID)
                    throw LocalPasskeyAuthenticator.Failure.keyUnavailable
                }
                try source.moveCredential(id: id, toSynchronized: targetScope)
            }
            try saveSynchronizedRecord(JSONEncoder().encode(binding), studentID: studentID, synchronizing: targetScope)
            // Commit the active scope durably before making the old binding unreachable.
            try saveSyncState(SyncState(enabled: targetScope, migration: migration), studentID: studentID)
        }
        UserDefaults.standard.set(targetScope, forKey: syncKey(studentID))
        // A failed cleanup leaves the committed state in the Keychain for the next access.
        try? finishMigrationCleanup(migration, studentID: studentID)
        return targetScope
    }

    private static func finishMigrationCleanup(_ migration: Migration, studentID: String) throws {
        let sourceScope = !migration.target
        if try synchronizedRecord(studentID: studentID, synchronizing: sourceScope)?.credentialID == migration.credentialID {
            let status = SecItemDelete(synchronizedQuery(studentID, synchronizing: sourceScope) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw LocalPasskeyAuthenticator.Failure.storage(status)
            }
        }
        try saveSyncState(SyncState(enabled: migration.target, migration: nil), studentID: studentID)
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
    static func authenticate(binding: AuthServerPasskeyBinding, studentID: String,
                             client: WUSTLoginClient, mode: Mode = .system,
                             destination: SchoolLoginDestination = .teaching) async throws {
        let result = try await client.loginWithPasskey(binding: binding, applicationName: "FiveEggs", destination: destination, authenticate: { request in
            #if DEBUG
            await LoginDiagnostics.record("\(destination) passkey challenge received")
            #endif
            let signed = try await assertion(request, binding: binding, studentID: studentID, mode: mode)
            #if DEBUG
            await LoginDiagnostics.record("\(destination) passkey assertion ready")
            #endif
            return signed
        })
        guard result.isSignedIn else { throw WUSTLoginClientError.notAuthenticated }
    }

    static func assertion(_ request: AuthServerPasskeyRequest, binding: AuthServerPasskeyBinding,
                                  studentID: String, mode: Mode) async throws -> AuthServerPasskeyAssertion {
        let scope = synchronizationEnabled(studentID: studentID)
        let stored = try synchronizedRecord(studentID: studentID, synchronizing: scope)
        let isSoftware = stored?.deviceID == binding.deviceID && stored?.userID == binding.userID
        let authenticator = LocalPasskeyAuthenticator(verificationMode: isSoftware ? .synchronizedSilent : mode.verificationMode,
                                                      synchronizesCredentials: scope)
        do {
            return try await authenticator.assert(request)
        } catch LocalPasskeyAuthenticator.Failure.keyUnavailable {
            guard isSoftware, let id = stored?.credentialID, request.allowedCredentialIDs.contains(id) else {
                throw LocalPasskeyAuthenticator.Failure.keyUnavailable
            }
            let state = try syncState(studentID: studentID)
            let retryScope: Bool
            if let migration = state.migration, migration.credentialID == id {
                retryScope = migration.target
            } else {
                retryScope = state.enabled
            }
            guard retryScope != scope else { throw LocalPasskeyAuthenticator.Failure.keyUnavailable }
            return try await LocalPasskeyAuthenticator(verificationMode: .synchronizedSilent,
                synchronizesCredentials: retryScope).assert(request)
        }
    }
}
