import Foundation
import SwiftUI

/// One review session. No school client, keychain, account cache or CloudKit access.
@MainActor
@Observable
final class ReviewDemoState {
    struct Order: Identifiable {
        let id = UUID()
        let device: String
        let mode: String
        let price: String
        let date: Date
    }

    let evaluations = DemoEvaluations()
    var room = "学生公寓洗衣房"
    var follows: Set<String> = ["洗衣机 08"]
    var orders = [
        Order(device: "洗衣机 08", mode: "标准洗", price: "4.00", date: .now.addingTimeInterval(-3600)),
        Order(device: "直饮水机 03", mode: "常温水", price: "0.30", date: .now.addingTimeInterval(-7200))
    ]

    let domain: String
    let defaults: UserDefaults
    var passkeyConfigured = false
    var biometricEnabled = false
    var tokenConfigured = false
    var cacheDate: Date? = .now
    let learningDate = Date.now
    var disconnectedPlatforms: Set<CampusTool> = []
    var cloudLearning = false
    var cloudEnabled = false
    var cloudMeters = false
    var cloudSynced = false
    var cloudTimetable = true
    var cloudCustomCourses = true
    var cloudCustomExams = false
    var cloudPreferences = true
    var cloudCaches = true
    var cloudOTP = true
    var cloudPasskey = true
    var cloudLaundry = false
    static let verificationCode = "123456"

    init() {
        domain = "top.listfx.FiveEggs.review.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: domain)!
    }

    var verificationPreference: VerificationPreference {
        VerificationPreference(rawValue: defaults.string(forKey: VerificationPreference.storageKey) ?? "") ?? .sms
    }

    func removePasskey() {
        passkeyConfigured = false
        biometricEnabled = false
        if defaults.string(forKey: CampusNetworkPreference.silentLoginKey) == "passkey" {
            defaults.set("automatic", forKey: CampusNetworkPreference.silentLoginKey)
        }
    }

    func validateCode(_ code: String) throws {
        guard code == Self.verificationCode else { throw ReviewVerificationError.wrongCode }
    }

    func finish() {
        defaults.removePersistentDomain(forName: domain)
        passkeyConfigured = false
        biometricEnabled = false
        tokenConfigured = false
        cloudEnabled = false
        cloudMeters = false
        cloudSynced = false
        cacheDate = nil
    }
}

private enum ReviewVerificationError: LocalizedError {
    case wrongCode
    var errorDescription: String? { String(localized: "演示验证码为 123456，请检查后重试。") }
}
