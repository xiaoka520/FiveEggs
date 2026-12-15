import CryptoKit
import Foundation
import Security

/// The opt-in is local to this installation and campus account. Only the
/// Keychain items are synchronizable, never the permission to use a password.
struct LearningSync {
    let studentID: String
    private var preference: String {
        "learning.keychain.v1." + SHA256.hash(data: Data(studentID.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    var enabled: Bool { !studentID.isEmpty && UserDefaults.standard.bool(forKey: preference) }

    enum Platform: String, CaseIterable { case chaoxing, zhihuishu, welearn }
    struct Credential: Codable, Equatable {
        let account: String
        let password: String
    }

    private func credentials(_ platform: Platform) -> LearningItem {
        LearningItem(service: platform.rawValue + ".credentials", studentID: studentID, cloud: true)
    }

    func credential(_ platform: Platform) throws -> Credential? {
        guard enabled, let bytes = try credentials(platform).read() else { return nil }
        let value = try JSONDecoder().decode(Credential.self, from: bytes)
        guard !value.account.isEmpty, !value.password.isEmpty,
              platform == .welearn || value.account == studentID else { throw CocoaError(.fileReadCorruptFile) }
        return value
    }

    func save(_ platform: Platform, account: String, password: String) throws {
        guard enabled, !account.isEmpty, !password.isEmpty,
              platform == .welearn || account == studentID else { return }
        try credentials(platform).write(JSONEncoder().encode(Credential(account: account, password: password)))
    }

    func deletePassword(_ platform: Platform) throws {
        if enabled { try credentials(platform).remove() }
    }

    func setEnabled(_ value: Bool, campusPassword: String? = nil) throws {
        guard !studentID.isEmpty, enabled != value else { return }
        // Import legacy local sessions only if no synced session is already present.
        for platform in Platform.allCases {
            let local = LearningItem(service: platform.rawValue, studentID: studentID, cloud: false)
            let synced = LearningItem(service: platform.rawValue, studentID: studentID, cloud: true)
            if value {
                if let data = try local.read(), try synced.read() == nil { try synced.write(data) }
            } else if let data = try synced.read() {
                try local.write(data)
            } else {
                try local.remove()
            }
        }
        if value, let password = campusPassword, !password.isEmpty, try credentials(.chaoxing).read() == nil {
            try credentials(.chaoxing).write(JSONEncoder().encode(Credential(account: studentID, password: password)))
        }
        UserDefaults.standard.set(value, forKey: preference)
        if value {
            for platform in Platform.allCases {
                try? LearningItem(service: platform.rawValue, studentID: studentID, cloud: false).remove()
            }
        }
    }

    func removeCloudItems() throws {
        guard !enabled else { throw CocoaError(.fileWriteNoPermission) }
        for platform in Platform.allCases {
            try credentials(platform).remove()
            try LearningItem(service: platform.rawValue, studentID: studentID, cloud: true).remove()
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

private struct LearningItem {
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
