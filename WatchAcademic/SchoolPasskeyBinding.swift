import CryptoKit
import Foundation
import Security
import WUSTFoundation

enum SchoolPasskey {
    enum Mode: String, Codable {
        case system, silentExperiment, synchronizedSilent

        var isSilent: Bool { self != .system }

        var verificationMode: LocalPasskeyAuthenticator.VerificationMode {
            switch self {
            case .system: .system
            case .silentExperiment: .silentExperiment
            case .synchronizedSilent: .synchronizedSilent
            }
        }
    }

    struct Record: Codable {
        let userID: String
        let deviceID: String
        // Missing on older records: never treat an existing user-presence key as silent.
        let mode: Mode?
        var credentialID: Data?
        // Label shown on the school's device list ("FiveEggs K7M2QX"); missing on older records.
        var label: String?
    }

    static func synchronizedQuery(_ studentID: String, synchronizing: Bool) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "top.listfx.FiveEggs.school-binding.synchronized.v1",
         kSecAttrAccount as String: studentID,
         kSecAttrSynchronizable as String: synchronizing,
         kSecUseDataProtectionKeychain as String: true]
    }

    static func synchronizedRecord(studentID: String, synchronizing: Bool) throws -> Record? {
        var query = synchronizedQuery(studentID, synchronizing: synchronizing)
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw LocalPasskeyAuthenticator.Failure.storage(status)
        }
        let record = try JSONDecoder().decode(Record.self, from: data)
        return record.deviceID.isEmpty ? nil : record
    }

    static func watchFingerprint(studentID: String, id: Data) -> Data {
        Data(SHA256.hash(data: Data(studentID.utf8) + Data([0]) + id))
    }
}
