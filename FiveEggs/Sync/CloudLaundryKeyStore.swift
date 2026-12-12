import CryptoKit
import Foundation
import Security

nonisolated enum CloudLaundryKeyStore {
    struct KeyUnavailable: Error {}

    static func load(owner: String, id: UUID) throws -> SymmetricKey {
        var query = attributes(owner: owner, id: id)
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound || status == errSecInteractionNotAllowed { throw KeyUnavailable() }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        guard let data = result as? Data, data.count == 32 else { throw CocoaError(.fileReadCorruptFile) }
        return SymmetricKey(data: data)
    }

    static func create(owner: String) throws -> (id: UUID, key: SymmetricKey) {
        // A CloudKit conditional save chooses which key ID wins if two devices initialize at once.
        let id = UUID()
        let key = SymmetricKey(size: .bits256)
        var item = attributes(owner: owner, id: id)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        item[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        return (id, key)
    }

    private static func attributes(owner: String, id: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "top.listfx.FiveEggs.cloud.laundry.v2",
            kSecAttrAccount as String: "\(owner)/\(id.uuidString)",
            kSecAttrSynchronizable as String: true,
            kSecUseDataProtectionKeychain as String: true
        ]
    }
}
