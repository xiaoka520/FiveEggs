import Foundation
import CryptoKit
import Security
import Testing
@testable import WUSTFoundation
@testable import FiveEggs

struct SchoolPasskeyTests {
    @Test @MainActor func legacyBindingNeverEnablesSilentAuthentication() throws {
        let account = "passkey-legacy-\(UUID())"
        defer { SchoolPasskey.remove(studentID: account) }
        let legacy = try JSONSerialization.data(withJSONObject: ["userID": "school-user", "deviceID": "device"])
        let encrypted = try AccountDataVault.seal(legacy, authenticating: Data(account.utf8))
        UserDefaults.standard.set(encrypted, forKey: "school-passkey-binding.v1.\(account)")
        #expect(try SchoolPasskey.mode(studentID: account) == .system)
        #expect(try SchoolPasskey.silentBinding(studentID: account) == nil)
        #expect(try SchoolPasskey.binding(studentID: account)?.deviceID == "device")
    }

    @Test @MainActor func onlyExplicitSilentBindingsAreEligibleForAutomaticRecovery() throws {
        let account = "passkey-mode-\(UUID())"
        let other = "passkey-mode-\(UUID())"
        defer { SchoolPasskey.remove(studentID: account); SchoolPasskey.remove(studentID: other) }
        let binding = AuthServerPasskeyBinding(userID: "school-user", deviceID: "device")
        try SchoolPasskey.save(binding, studentID: account, mode: .silentExperiment)
        #expect(try SchoolPasskey.mode(studentID: account) == .silentExperiment)
        #expect(try SchoolPasskey.silentBinding(studentID: account)?.deviceID == "device")
        #expect(try SchoolPasskey.silentBinding(studentID: other) == nil)
        try SchoolPasskey.save(binding, studentID: account, mode: .system)
        #expect(try SchoolPasskey.silentBinding(studentID: account) == nil)
        SchoolPasskey.remove(studentID: account)
        #expect(try SchoolPasskey.mode(studentID: account) == nil)
    }

    @Test @MainActor func bindingsAreAccountScopedAndRejectCopiedCiphertext() throws {
        let first = "passkey-test-\(UUID())"
        let second = "passkey-test-\(UUID())"
        defer {
            SchoolPasskey.remove(studentID: first)
            SchoolPasskey.remove(studentID: second)
        }
        try SchoolPasskey.save(AuthServerPasskeyBinding(userID: "school-user", deviceID: "device"), studentID: first)
        let restored = try #require(try SchoolPasskey.binding(studentID: first))
        #expect(restored.userID == "school-user")
        #expect(restored.deviceID == "device")
        #expect(try SchoolPasskey.binding(studentID: second) == nil)

        let ciphertext = try #require(UserDefaults.standard.data(forKey: "school-passkey-binding.v1.\(first)"))
        UserDefaults.standard.set(ciphertext, forKey: "school-passkey-binding.v1.\(second)")
        #expect(throws: (any Error).self) { try SchoolPasskey.binding(studentID: second) }

        SchoolPasskey.remove(studentID: first)
        #expect(try SchoolPasskey.binding(studentID: first) == nil)
    }
}

extension SchoolPasskeyTests {
    // A signed host is required for synchronizable Data Protection Keychain items.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FIVEEGGS_KEYCHAIN_TESTS"] == "1"))
    @MainActor func softwarePasskeyMovesBetweenCloudAndLocalWithoutChangingKey() async throws {
        let account = "passkey-scope-\(UUID())"
        let pref = "school-passkey-icloud.v1.\(account)"
        let stateQuery: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "top.listfx.FiveEggs.school-binding.sync-state.v1",
            kSecAttrAccount as String: account, kSecAttrSynchronizable as String: false,
            kSecUseDataProtectionKeychain as String: true]
        var credentialID: Data?
        defer {
            for scope in [true, false] {
                if let credentialID {
                    try? LocalPasskeyAuthenticator(verificationMode: .synchronizedSilent,
                        synchronizesCredentials: scope).removeCredential(id: credentialID)
                }
                let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: "top.listfx.FiveEggs.school-binding.synchronized.v1",
                    kSecAttrAccount as String: account, kSecAttrSynchronizable as String: scope,
                    kSecUseDataProtectionKeychain as String: true]
                SecItemDelete(query as CFDictionary)
            }
            SecItemDelete(stateQuery as CFDictionary)
            UserDefaults.standard.removeObject(forKey: pref)
        }
        // Exercise new registration with synchronization already disabled.
        try SchoolPasskey.setSynchronization(false, studentID: account)
        let options: [String: Any] = ["rp": ["id": "auth.wust.edu.cn"], "user": ["id": "AQID"],
            "challenge": AuthServerPasskeyService.encode(Data(repeating: 1, count: 32)),
            "pubKeyCredParams": [["type": "public-key", "alg": -7]]]
        let created = try await LocalPasskeyAuthenticator(verificationMode: .synchronizedSilent,
            synchronizesCredentials: false).create(optionsJSON: JSONSerialization.data(withJSONObject: options))
        let object = try #require(JSONSerialization.jsonObject(with: created) as? [String: Any])
        let encodedID = try #require(object["id"] as? String)
        let base64 = encodedID.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let id = try #require(Data(base64Encoded: base64 + String(repeating: "=", count: (4 - base64.count % 4) % 4)))
        credentialID = id
        try SchoolPasskey.save(AuthServerPasskeyBinding(userID: "synthetic", deviceID: account),
            studentID: account, mode: .synchronizedSilent, credentialID: id, label: "Synthetic")
        func keyRecord(_ scope: Bool) throws -> Data? {
            let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "cn.wustfoundation.local-passkey.v1.synchronized.v1",
                kSecAttrAccount as String: encodedID, kSecAttrSynchronizable as String: scope,
                kSecUseDataProtectionKeychain as String: true, kSecReturnData as String: true]
            var value: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &value)
            if status == errSecItemNotFound { return nil }
            guard status == errSecSuccess else { throw LocalPasskeyAuthenticator.Failure.storage(status) }
            return value as? Data
        }
        struct StoredKey: Decodable, Equatable {
            let id: Data
            let user: Data
            let rp: String
            let softwareKey: Data?
        }
        let original = try JSONDecoder().decode(StoredKey.self, from: #require(try keyRecord(false)))
        #expect(original.softwareKey != nil)
        #expect(try keyRecord(true) == nil)
        // Both directions must preserve the exact key, account binding and silent eligibility.
        for scope in [true, false, true] {
            try SchoolPasskey.setSynchronization(scope, studentID: account)
            #expect(SchoolPasskey.synchronizationEnabled(studentID: account) == scope)
            let expected = scope ? SchoolPasskey.watchFingerprint(studentID: account, id: id) : nil
            #expect(SchoolPasskey.watchBinding(studentID: account) == expected)
            if scope {
                let key = SchoolPasskey.watchSyncKey(account)
                defer { UserDefaults.standard.removeObject(forKey: key) }
                #expect(SchoolPasskey.watchSyncEnabled(studentID: account))
                UserDefaults.standard.set(false, forKey: key)
                #expect(SchoolPasskey.watchBinding(studentID: account) == nil)
                #expect(SchoolPasskey.watchSyncEnabled(studentID: account + "-other"))
                #expect(SchoolPasskey.synchronizationEnabled(studentID: account))
                UserDefaults.standard.set(true, forKey: key)
                #expect(SchoolPasskey.watchBinding(studentID: account) == expected)
            }
            let watchKey = LocalPasskeyAuthenticator(verificationMode: .synchronizedSilent)
            #expect(try watchKey.hasSynchronizedCredential(id: id) == scope)
            #expect(try SchoolPasskey.silentBinding(studentID: account)?.deviceID == account)
            #expect(try JSONDecoder().decode(StoredKey.self, from: #require(try keyRecord(scope))) == original)
            #expect(try keyRecord(!scope) == nil)
            let request = AuthServerPasskeyRequest(challenge: Data(repeating: 2, count: 32),
                relyingPartyID: "auth.wust.edu.cn", allowedCredentialIDs: [id],
                timeoutMilliseconds: nil, userVerificationPreference: nil)
            let assertion = try await LocalPasskeyAuthenticator(verificationMode: .synchronizedSilent,
                synchronizesCredentials: scope).assert(request)
            var signed = assertion.authenticatorData
            signed.append(Data(SHA256.hash(data: assertion.clientDataJSON)))
            let privateKey = try P256.Signing.PrivateKey(x963Representation: #require(original.softwareKey))
            #expect(try privateKey.publicKey.isValidSignature(
                P256.Signing.ECDSASignature(derRepresentation: assertion.signature), for: signed))
            #expect(assertion.authenticatorData[32] == (scope ? 0x1d : 0x0d))
        }
        // Simulate interruption after the key moved but before the binding or active scope changed.
        let journal = try JSONSerialization.data(withJSONObject: [
            "enabled": true, "migration": ["target": false, "credentialID": id.base64EncodedString()]
        ])
        let status = SecItemUpdate(stateQuery as CFDictionary, [kSecValueData as String: journal] as CFDictionary)
        try #require(status == errSecSuccess)
        try LocalPasskeyAuthenticator(verificationMode: .synchronizedSilent).moveCredential(id: id, toSynchronized: false)
        #expect(try keyRecord(true) == nil)
        #expect(try SchoolPasskey.binding(studentID: account)?.deviceID == account)
        UserDefaults.standard.removeObject(forKey: pref)
        #expect(!SchoolPasskey.synchronizationEnabled(studentID: account))
        #expect(try JSONDecoder().decode(StoredKey.self, from: #require(try keyRecord(false))) == original)
        try SchoolPasskey.setSynchronization(true, studentID: account)
        // Missing key material must fail without changing the setting or discarding the binding.
        try LocalPasskeyAuthenticator(verificationMode: .synchronizedSilent).removeCredential(id: id)
        #expect(throws: (any Error).self) { try SchoolPasskey.setSynchronization(false, studentID: account) }
        #expect(SchoolPasskey.synchronizationEnabled(studentID: account))
        #expect(try SchoolPasskey.binding(studentID: account)?.deviceID == account)
    }
}
