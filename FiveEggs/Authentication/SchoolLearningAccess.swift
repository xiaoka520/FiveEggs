import CryptoKit
import Foundation

/// School SSO permission belongs to one student and platform.
/// A synced session never grants permission to initiate a new school login.
struct SchoolLearningAccess {
    enum Platform: String, CaseIterable { case chaoxing, zhihuishu }

    let platform: Platform
    let studentID: String

    // Preserve both historical preference keys so upgrading never changes consent.
    private var consentKey: String {
        let prefix: String
        let input: String
        switch platform {
        case .chaoxing:
            prefix = "learning.keychain.v1."
            input = studentID
        case .zhihuishu:
            prefix = "zhihuishu.schoolSSOConsent.v1."
            input = "zhihuishu.tasks." + studentID
        }
        let digest = SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
        return prefix + digest + (platform == .chaoxing ? ".chaoxing.connected" : "")
    }

    private var grant: LearningItem {
        LearningItem(service: platform.rawValue + ".consent.v2", studentID: studentID, cloud: true)
    }

    private var synced: Bool { LearningSync(studentID: studentID).syncsRenewal }

    func isRevoked() throws -> Bool {
        guard synced else { return false }
        return try grant.read() == Data([0])
    }

    var allowsAutomaticLogin: Bool {
        get {
            guard !studentID.isEmpty else { return false }
            if synced { return (try? grant.read()) == Data([1]) }
            return UserDefaults.standard.bool(forKey: consentKey)
        }
        nonmutating set {
            do { try setPermission(newValue) }
            catch { LearningLoginRetry.log(platform.rawValue, "storageFailed", error: error) }
        }
    }

    func setPermission(_ allowed: Bool) throws {
        guard !studentID.isEmpty else { return }
        // An explicit denial survives migration from an older offline installation.
        if synced { try grant.write(Data([allowed ? 1 : 0])) }
        else { setDevicePermission(allowed) }
    }

    private func setDevicePermission(_ allowed: Bool) {
        if allowed { UserDefaults.standard.set(true, forKey: consentKey) }
        else { UserDefaults.standard.removeObject(forKey: consentKey) }
    }

    func migrate(toCloud: Bool) throws {
        let current = try grant.read()
        if toCloud {
            if current == nil && UserDefaults.standard.bool(forKey: consentKey) { try grant.write(Data([1])) }
        } else {
            setDevicePermission(current == Data([1]))
        }
    }

    func removeSyncedGrant() throws { try grant.remove() }

    func sessions<Snapshot: Codable>() -> LearningSessionStore<Snapshot> {
        LearningSessionStore(service: platform.rawValue, studentID: studentID)
    }
}
