import CryptoKit
import Foundation

/// School SSO permission belongs to one student and platform.
/// A synced session never grants permission to initiate a new school login.
struct SchoolLearningAccess {
    enum Platform: String, CaseIterable { case chaoxing, zhihuishu }

    let platform: Platform
    let studentID: String

    private var accountDigest: String {
        let input = platform == .zhihuishu ? "zhihuishu.tasks." + studentID : studentID
        return SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private var consentKey: String {
        switch platform {
        case .chaoxing: "learning.keychain.v1." + accountDigest + ".chaoxing.connected"
        case .zhihuishu: "zhihuishu.schoolSSOConsent.v1." + accountDigest
        }
    }

    private var legacyConsentKey: String? {
        guard platform == .zhihuishu, !studentID.isEmpty else { return nil }
        return "zhihuishu.savedPasswordConsent.v1." + accountDigest
    }

    // 只迁移同一学号的授权标记，不读取旧密码。先落盘新决定，再清理旧标记。
    func migrateLegacyConsent() throws {
        let defaults = UserDefaults.standard
        guard let key = legacyConsentKey, defaults.bool(forKey: key) else { return }
        if synced {
            if try grant.read() == nil { try grant.write(Data([1])) }
        } else if defaults.object(forKey: consentKey) == nil {
            setDevicePermission(true)
        }
        defaults.removeObject(forKey: key)
        LearningLoginRetry.log(platform.rawValue, "legacyConsentMigrated")
    }

    private var grant: LearningItem {
        LearningItem(service: platform.rawValue + ".consent.v2", studentID: studentID, cloud: true)
    }

    private var synced: Bool { LearningSync(studentID: studentID).syncsRenewal }

    func isRevoked() throws -> Bool {
        guard synced else { return false }
        return try grant.read() == Data([0])
    }

    // nil means a synced decision has not arrived. An explicit denial is final.
    func permission() throws -> Bool? {
        guard !studentID.isEmpty else { return false }
        guard synced else { return UserDefaults.standard.bool(forKey: consentKey) }
        guard let decision = try grant.read() else { return nil }
        return decision == Data([1])
    }

    var allowsAutomaticLogin: Bool {
        get { (try? permission()) == true }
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
        if let key = legacyConsentKey { UserDefaults.standard.removeObject(forKey: key) }
    }

    private func setDevicePermission(_ allowed: Bool) {
        if allowed { UserDefaults.standard.set(true, forKey: consentKey) }
        else { UserDefaults.standard.removeObject(forKey: consentKey) }
    }

    func migrate(toCloud: Bool) throws {
        try migrateLegacyConsent()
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
