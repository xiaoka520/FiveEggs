import Foundation
import Testing
@testable import FiveEggs

@MainActor
struct ReviewDemoStateTests {
    @Test func sessionsHaveIndependentPreferencesAndSecurityState() {
        let first = ReviewDemoState()
        let second = ReviewDemoState()
        defer { first.finish(); second.finish() }
        #expect(first.verificationPreference == .sms)
        first.defaults.set("email", forKey: VerificationPreference.storageKey)
        first.passkeyConfigured = true
        first.biometricEnabled = true
        first.tokenConfigured = true
        #expect(first.verificationPreference == .email)
        #expect(second.verificationPreference == .sms)
        #expect(!second.passkeyConfigured)
        #expect(!second.biometricEnabled)
        #expect(!second.tokenConfigured)
        #expect(first.domain != second.domain)
    }

    @Test func removingDemoKeyResetsBiometricsAndSelectedCredential() {
        let review = ReviewDemoState()
        defer { review.finish() }
        review.passkeyConfigured = true
        review.biometricEnabled = true
        review.defaults.set("passkey", forKey: CampusNetworkPreference.silentLoginKey)
        review.removePasskey()
        #expect(!review.passkeyConfigured)
        #expect(!review.biometricEnabled)
        #expect(review.defaults.string(forKey: CampusNetworkPreference.silentLoginKey) == "automatic")
    }

    @Test func codeValidationAndCleanupNeverTouchRealPreference() throws {
        let review = ReviewDemoState()
        let real = UserDefaults.standard.object(forKey: VerificationPreference.storageKey) as? String
        review.defaults.set("email", forKey: VerificationPreference.storageKey)
        try review.validateCode("123456")
        #expect(throws: (any Error).self) { try review.validateCode("000000") }
        review.finish()
        #expect(review.defaults.persistentDomain(forName: review.domain)?.isEmpty != false)
        #expect(UserDefaults.standard.object(forKey: VerificationPreference.storageKey) as? String == real)
    }
}
