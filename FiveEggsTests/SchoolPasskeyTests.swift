import Foundation
import Testing
import WUSTFoundation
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
