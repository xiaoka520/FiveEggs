import CryptoKit
import Foundation
import Security
import WUSTFoundation

/// Each installation opts in separately. Older grants covered sessions only for PTA and Educg.
struct LearningSync {
    let studentID: String
    private var preference: String {
        "learning.keychain.v1." + SHA256.hash(data: Data(studentID.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    var enabled: Bool { !studentID.isEmpty && UserDefaults.standard.bool(forKey: preference) }

    var syncsRenewal: Bool { enabled && UserDefaults.standard.bool(forKey: preference + ".renewal.v2") }

    // Earlier versions obtained consent for only the other three platforms.
    var syncsEducg: Bool { enabled && UserDefaults.standard.bool(forKey: preference + ".educg") }

    func includeEducg() throws {
        guard enabled, !syncsEducg else { return }
        try migrateSession("educg", toCloud: true)
        UserDefaults.standard.set(true, forKey: preference + ".educg")
        try? LearningItem(service: "educg", studentID: studentID, cloud: false).remove()
    }

    var syncsPTA: Bool { enabled && UserDefaults.standard.bool(forKey: preference + ".pta") }

    func includePTA() throws {
        guard enabled, !syncsPTA else { return }
        try migrateSession("pta", toCloud: true)
        UserDefaults.standard.set(true, forKey: preference + ".pta")
        try? LearningItem(service: "pta", studentID: studentID, cloud: false).remove()
    }

    var allowsWeLearnRenewal: Bool {
        get { !UserDefaults.standard.bool(forKey: preference + ".welearn.disableRenewal") }
        nonmutating set { UserDefaults.standard.set(!newValue, forKey: preference + ".welearn.disableRenewal") }
    }

    // Password APIs exclude school-only Zhihuishu. Its old records are deletion-only.
    enum PasswordPlatform: String, CaseIterable { case chaoxing, welearn }
    private static let sessionServices = ["chaoxing", "zhihuishu", "welearn"]

    func removeLegacyZhihuishuLocalPassword() throws {
        try LearningItem(service: "zhihuishu.renewal", studentID: studentID, cloud: false).remove()
    }

    private func removeLegacyZhihuishuCloudPassword() throws {
        try LearningItem(service: "zhihuishu.credentials", studentID: studentID, cloud: true).remove()
    }

    func removeLegacyZhihuishuCloudPasswordIfEnabled() throws {
        if enabled { try removeLegacyZhihuishuCloudPassword() }
    }

    struct Credential: Codable, Equatable {
        let account: String
        let password: String
    }

    enum RenewalPlatform: String, CaseIterable { case welearn, pta, educg }

    private func renewalItem(_ platform: RenewalPlatform, cloud: Bool) -> LearningItem {
        LearningItem(service: platform.rawValue + (cloud ? ".credentials" : ".renewal"), studentID: studentID, cloud: cloud)
    }

    func clearDeviceLogin(_ platform: RenewalPlatform) throws {
        try renewalItem(platform, cloud: false).remove()
    }

    func setRenewalLogin(_ platform: RenewalPlatform, account: String, password: String?) throws {
        guard !studentID.isEmpty else { throw CocoaError(.fileWriteUnknown) }
        let item = renewalItem(platform, cloud: syncsRenewal)
        guard let password, !password.isEmpty, !account.isEmpty else {
            if syncsRenewal {
                // Do not let an older device re-upload a password after sign-out.
                try item.write(JSONEncoder().encode(Credential(account: "", password: "")))
            } else {
                try item.remove()
            }
            return
        }
        try item.write(JSONEncoder().encode(Credential(account: account, password: password)))
    }

    func renewalLogin(_ platform: RenewalPlatform) throws -> Credential? {
        guard !studentID.isEmpty,
              let data = try renewalItem(platform, cloud: syncsRenewal).read() else { return nil }
        let value = try JSONDecoder().decode(Credential.self, from: data)
        guard !value.account.isEmpty, !value.password.isEmpty else { return nil }
        return value
    }

    private struct AccountLabel: Decodable { let account: String? }

    private func migrateRenewal(_ platform: RenewalPlatform, toCloud: Bool) throws {
        let local = renewalItem(platform, cloud: false)
        let cloud = renewalItem(platform, cloud: true)
        let destination = toCloud ? cloud : local
        if toCloud, try cloud.read() != nil { return }
        guard let data = try (toCloud ? local : cloud).read() else {
            if !toCloud { try local.remove() }
            return
        }
        let value = try JSONDecoder().decode(Credential.self, from: data)
        guard !value.account.isEmpty, !value.password.isEmpty else {
            if !toCloud { try local.remove() }
            return
        }
        // Never pair a local password with another account's synced session or web login.
        if let snapshot = try LearningItem(service: platform.rawValue, studentID: studentID, cloud: true).read(),
           try JSONDecoder().decode(AccountLabel.self, from: snapshot).account != value.account {
            if !toCloud { try local.remove() }
            return
        }
        try destination.write(data)
    }

    private func credentials(_ platform: PasswordPlatform) -> LearningItem {
        LearningItem(service: platform.rawValue + ".credentials", studentID: studentID, cloud: true)
    }

    func credential(_ platform: PasswordPlatform) throws -> Credential? {
        guard enabled, let bytes = try credentials(platform).read() else { return nil }
        let value = try JSONDecoder().decode(Credential.self, from: bytes)
        if value.account.isEmpty && value.password.isEmpty { return nil }
        guard !value.account.isEmpty, !value.password.isEmpty,
              platform == .welearn || value.account == studentID else { throw CocoaError(.fileReadCorruptFile) }
        return value
    }

    func save(_ platform: PasswordPlatform, account: String, password: String) throws {
        guard enabled, !account.isEmpty, !password.isEmpty,
              platform == .welearn || account == studentID else { return }
        try credentials(platform).write(JSONEncoder().encode(Credential(account: account, password: password)))
    }

    func deletePassword(_ platform: PasswordPlatform) throws {
        if enabled { try credentials(platform).remove() }
    }

    private func migrateSession(_ service: String, toCloud: Bool) throws {
        let local = LearningItem(service: service, studentID: studentID, cloud: false)
        let synced = LearningItem(service: service, studentID: studentID, cloud: true)
        if toCloud {
            if let data = try local.read(), try synced.read() == nil { try synced.write(data) }
        } else if let data = try synced.read() {
            try local.write(data)
        } else {
            try local.remove()
        }
    }

    func setEnabled(_ value: Bool, campusPassword: String? = nil) throws {
        guard !studentID.isEmpty, enabled != value || (value && !syncsRenewal) else { return }
        let upgrading = enabled && value
        let services = Self.sessionServices + ((value || syncsEducg) ? ["educg"] : [])
            + ((value || syncsPTA) ? ["pta"] : [])
        if upgrading {
            if !syncsPTA { try includePTA() }
            if !syncsEducg { try includeEducg() }
        } else {
            for service in services { try migrateSession(service, toCloud: value) }
        }
        if value, let password = campusPassword, !password.isEmpty, try credentials(.chaoxing).read() == nil {
            try credentials(.chaoxing).write(JSONEncoder().encode(Credential(account: studentID, password: password)))
        }
        if value || syncsRenewal {
            for platform in RenewalPlatform.allCases { try migrateRenewal(platform, toCloud: value) }
            for platform in SchoolLearningAccess.Platform.allCases {
                try SchoolLearningAccess(platform: platform, studentID: studentID).migrate(toCloud: value)
            }
        }
        UserDefaults.standard.set(value, forKey: preference + ".renewal.v2")
        UserDefaults.standard.set(value, forKey: preference + ".pta")
        UserDefaults.standard.set(value, forKey: preference + ".educg")
        UserDefaults.standard.set(value, forKey: preference)
        if value {
            for platform in RenewalPlatform.allCases { try? clearDeviceLogin(platform) }
            for service in services {
                try? LearningItem(service: service, studentID: studentID, cloud: false).remove()
            }
        }
    }

    func removeCloudItems() throws {
        guard !enabled else { throw CocoaError(.fileWriteNoPermission) }
        try LearningItem(service: "pta", studentID: studentID, cloud: true).remove()
        try LearningItem(service: "educg", studentID: studentID, cloud: true).remove()
        for platform in SchoolLearningAccess.Platform.allCases {
            try SchoolLearningAccess(platform: platform, studentID: studentID).removeSyncedGrant()
        }
        for platform in [RenewalPlatform.educg, .pta] { try renewalItem(platform, cloud: true).remove() }
        try removeLegacyZhihuishuCloudPassword()
        for platform in PasswordPlatform.allCases { try credentials(platform).remove() }
        for service in Self.sessionServices {
            try LearningItem(service: service, studentID: studentID, cloud: true).remove()
        }
    }
}

struct LearningSessionStore<Snapshot: Codable> {
    let service: String
    let studentID: String

    var sync: LearningSync { LearningSync(studentID: studentID) }
    private var item: LearningItem { LearningItem(service: service, studentID: studentID, cloud: sync.enabled) }

    func snapshot() throws -> Snapshot? {
        try item.read().map { try JSONDecoder().decode(Snapshot.self, from: $0) }
    }

    func save(_ snapshot: Snapshot) throws {
        try item.write(JSONEncoder().encode(snapshot))
    }

    func deleteSnapshot() -> Bool {
        do { try item.remove(); return true } catch { return false }
    }
}

struct LearningItem {
    let service: String
    let studentID: String
    let cloud: Bool

    private var query: [String: Any] {
        let prefix = Bundle.main.bundleIdentifier ?? "top.listfx.FiveEggs"
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: prefix + (cloud ? ".learning.sync.v1." : ".") + service,
            kSecAttrAccount as String: studentID,
            kSecAttrSynchronizable as String: cloud,
            kSecUseDataProtectionKeychain as String: true
        ]
    }

    func read() throws -> Data? {
        var search = query
        search[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        guard cloud else { return data }
        return try (data as NSData).decompressed(using: .lzfse) as Data
    }

    func write(_ data: Data) throws {
        let encoded = cloud ? try (data as NSData).compressed(using: .lzfse) as Data : data
        let values: [String: Any] = [
            kSecValueData as String: encoded,
            kSecAttrAccessible as String: cloud ? kSecAttrAccessibleWhenUnlocked : kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(values) { _, value in value } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}

/// Keep campus SSO, library and teaching cookies out of the Chaoxing record.
nonisolated struct ChaoxingCookie: Codable, Equatable, Sendable {
    let name: String
    let value: String
    let domain: String
    let path: String
    let expires: Date?
    let httpOnly: Bool

    private static func allowed(_ domain: String) -> Bool {
        let host = domain.lowercased()
        return host == "chaoxing.com" || host.hasSuffix(".chaoxing.com")
    }

    init?(_ cookie: HTTPCookie) {
        guard Self.allowed(cookie.domain) else { return nil }
        name = cookie.name
        value = cookie.value
        domain = cookie.domain
        path = cookie.path
        expires = cookie.expiresDate
        httpOnly = cookie.isHTTPOnly
    }

    func restore(at date: Date) -> HTTPCookie? {
        guard Self.allowed(domain), expires.map({ $0 > date }) ?? true else { return nil }
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: name, .value: value, .domain: domain, .path: path, .secure: "TRUE"
        ]
        if let expires { properties[.expires] = expires }
        if httpOnly { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
        return HTTPCookie(properties: properties)
    }
}

/// A single active, account-bearing snapshot per campus profile.
struct EducgSessionStore {
    let studentID: String
    private var item: LearningItem {
        LearningItem(service: "educg", studentID: studentID, cloud: LearningSync(studentID: studentID).syncsEducg)
    }

    private var sync: LearningSync { LearningSync(studentID: studentID) }

    func setRenewal(account: String, password: String?) throws {
        try sync.setRenewalLogin(.educg, account: account, password: password)
    }

    func revokeRenewal() throws { try setRenewal(account: "", password: nil) }

    func renewalCredential() throws -> LearningSync.Credential? {
        try sync.renewalLogin(.educg)
    }

    func renewalPassword(for account: String) throws -> String? {
        guard let credential = try renewalCredential(), credential.account == account else { return nil }
        return credential.password
    }

    func matches(_ snapshot: EducgSessionSnapshot?) throws -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(snapshot) == encoder.encode(read())
    }

    func read() throws -> EducgSessionSnapshot? {
        guard let data = try item.read() else { return nil }
        let snapshot = try JSONDecoder().decode(EducgSessionSnapshot.self, from: data)
        guard snapshot.account?.isEmpty == false else { throw CocoaError(.fileReadCorruptFile) }
        return snapshot
    }

    func save(_ snapshot: EducgSessionSnapshot) throws {
        guard snapshot.account?.isEmpty == false else { throw CocoaError(.fileWriteUnknown) }
        try item.write(JSONEncoder().encode(snapshot))
    }

    func removeSnapshot() throws { try item.remove() }

    func remove() throws {
        let account = (try? read()?.account) ?? (try? renewalCredential()?.account)
        try revokeRenewal()
        try item.remove()
        if let account {
            try EducgTaskCache(studentID: studentID, account: account).clear()
        }
    }
}

struct PTASessionStore {
    let studentID: String
    var sync: LearningSync { LearningSync(studentID: studentID) }
    private var item: LearningItem {
        LearningItem(service: "pta", studentID: studentID, cloud: sync.syncsPTA)
    }

    func read() throws -> PTASessionSnapshot? {
        guard let data = try item.read() else { return nil }
        return try JSONDecoder().decode(PTASessionSnapshot.self, from: data)
    }

    func matches(_ snapshot: PTASessionSnapshot?) throws -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(snapshot) == encoder.encode(read())
    }

    func save(_ snapshot: PTASessionSnapshot) throws {
        try item.write(JSONEncoder().encode(snapshot))
    }

    func remove() throws { try item.remove() }
}
