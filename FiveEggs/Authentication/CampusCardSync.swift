import Foundation

/// One per-student opt-in controls the Keychain credential and the private CloudKit meter record.
struct CampusCardSync {
    let studentID: String

    private var key: String { "campusCard.sync.v1." + CloudPayloadCrypto.recordName(studentID: studentID) }
    var enabled: Bool { !studentID.isEmpty && UserDefaults.standard.bool(forKey: key) }
    var active: LearningItem { CampusCardCredential.item(for: studentID, cloud: enabled) }

    func setEnabled(_ value: Bool) throws {
        guard !studentID.isEmpty, enabled != value else { return }
        let local = CampusCardCredential.item(for: studentID)
        let cloud = CampusCardCredential.item(for: studentID, cloud: true)
        let remote = try cloud.read().map { try JSONDecoder().decode(CampusCardCredential.self, from: $0) }
        if value {
            if let bytes = try local.read() {
                let saved = try JSONDecoder().decode(CampusCardCredential.self, from: bytes)
                guard remote == nil || remote?.account == saved.account else { throw SyncError.accountConflict }
                if remote == nil || (saved.modifiedAt ?? .distantPast) > (remote?.modifiedAt ?? .distantPast) {
                    try cloud.write(bytes)
                }
                try local.remove()
            }
        } else if let remote {
            try local.write(JSONEncoder().encode(remote))
        } else {
            try local.remove()
        }
        UserDefaults.standard.set(value, forKey: key)
    }

    var hasSyncedLogin: Bool {
        !studentID.isEmpty && (try? CampusCardCredential.item(for: studentID, cloud: true).read()) != nil
    }

    func deleteSyncedLogin() throws {
        guard !enabled else { return }
        try CampusCardCredential.item(for: studentID, cloud: true).remove()
    }

    // Signing out of the school on one device must not delete another device's Keychain item.
    func clearDevice() throws {
        try CampusCardCredential.item(for: studentID).remove()
        UserDefaults.standard.removeObject(forKey: key)
    }

    enum SyncError: Error { case accountConflict }
}
