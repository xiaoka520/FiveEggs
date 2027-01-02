import CryptoKit
import Foundation
import Security
import OSLog

nonisolated enum AccountPasswordVault {
    static func encrypt(_ password: String, studentID: String) throws -> Data {
        try AccountDataVault.seal(Data(password.utf8), authenticating: Data(studentID.utf8))
    }

    static func decrypt(_ encryptedPassword: Data, studentID: String) throws -> String {
        let bytes = try AccountDataVault.open(encryptedPassword, authenticating: Data(studentID.utf8))
        guard let password = String(data: bytes, encoding: .utf8) else {
            throw EncodingError.invalidEncoding
        }
        return password
    }

    private enum EncodingError: Error {
        case invalidEncoding
    }
}

nonisolated enum AccountDataVault {
    static func seal(_ data: Data, authenticating identity: Data) throws -> Data {
        let sealed = try AES.GCM.seal(
            data,
            using: key(createIfMissing: true),
            authenticating: identity
        )
        guard let combined = sealed.combined else { throw keychainError(errSecDecode) }
        return combined
    }

    static func open(_ data: Data, authenticating identity: Data) throws -> Data {
        try withReader { try $0(data, identity) }
    }

    // One synchronous read batch only. Never keep a key across tasks or device locks.
    static func withReader<Value>(_ body: ((Data, Data) throws -> Data) throws -> Value) throws -> Value {
        let localKey = try key(createIfMissing: false)
        return try body { data, identity in
            try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: localKey, authenticating: identity)
        }
    }

    private static var keyAttributes: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Bundle.main.bundleIdentifier ?? "top.listfx.FiveEggs",
            kSecAttrAccount as String: "account-password-encryption-key"
        ]
    }

    private static func key(createIfMissing: Bool) throws -> SymmetricKey {
        do {
            return try key(createIfMissing: createIfMissing, useDataProtection: true)
        } catch let error as NSError {
            #if os(macOS)
            guard error.domain == NSOSStatusErrorDomain,
                  error.code == Int(errSecMissingEntitlement) ||
                    (!createIfMissing && error.code == Int(errSecItemNotFound)) else { throw error }
            return try key(createIfMissing: createIfMissing, useDataProtection: false)
            #else
            throw error
            #endif
        }
    }

    private static func key(createIfMissing: Bool, useDataProtection: Bool) throws -> SymmetricKey {
        var attributes = keyAttributes
        attributes[kSecUseDataProtectionKeychain as String] = useDataProtection
        var query = attributes
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        let interval = AppDebug.performance.beginInterval("AccountKeyRead", id: AppDebug.performance.makeSignpostID())
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        AppDebug.performance.endInterval("AccountKeyRead", interval)
        if status == errSecSuccess {
            guard let data = item as? Data, data.count == 32 else {
                throw keychainError(errSecDecode)
            }
            return SymmetricKey(data: data)
        }
        guard status == errSecItemNotFound, createIfMissing else { throw keychainError(status) }

        let key = SymmetricKey(size: .bits256)
        if useDataProtection {
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        }
        attributes[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        let addStatus = SecItemAdd(attributes as CFDictionary, nil)
        if addStatus == errSecDuplicateItem {
            return try self.key(createIfMissing: false, useDataProtection: useDataProtection)
        }
        guard addStatus == errSecSuccess else { throw keychainError(addStatus) }
        return key
    }

    private static func keychainError(_ status: OSStatus) -> NSError {
        NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
}
