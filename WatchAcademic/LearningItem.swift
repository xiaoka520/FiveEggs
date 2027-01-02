import Foundation
import Security

struct LearningItem {
    let service: String
    let studentID: String
    let cloud: Bool

    private var query: [String: Any] {
        #if os(watchOS)
        // Synced card credentials belong to the paired app's shared access group.
        let prefix = cloud && service == "campusCard.renewal" ? "top.listfx.FiveEggs" : (Bundle.main.bundleIdentifier ?? "top.listfx.FiveEggs")
        #else
        let prefix = Bundle.main.bundleIdentifier ?? "top.listfx.FiveEggs"
        #endif
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: prefix + (cloud ? ".learning.sync.v1." : ".") + service,
            kSecAttrAccount as String: studentID,
            kSecAttrSynchronizable as String: cloud,
            kSecUseDataProtectionKeychain as String: true
        ]
    }

    #if os(watchOS)
    func matchingAccounts() throws -> [String] {
        var search = query
        search.removeValue(forKey: kSecAttrAccount as String)
        search[kSecMatchLimit as String] = kSecMatchLimitAll
        search[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        guard status == errSecSuccess, let rows = result as? [[String: Any]] else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        return rows.compactMap { $0[kSecAttrAccount as String] as? String }
    }
    #endif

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

    func write(_ data: Data, updateOnly: Bool = false) throws {
        let encoded = cloud ? try (data as NSData).compressed(using: .lzfse) as Data : data
        let values: [String: Any] = [
            kSecValueData as String: encoded,
            kSecAttrAccessible as String: cloud ? kSecAttrAccessibleWhenUnlocked : kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound && !updateOnly {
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
