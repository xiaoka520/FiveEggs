import Foundation
import SwiftData
import WUSTFoundation

@Model
final class WUSTAccount {
    @Attribute(.unique) var studentID: String
    @Attribute(.unique) var phoneNumber: String?
    var lastLoginAt: Date? = nil
    private(set) var encryptedPassword: Data? = nil
    private var encryptedProfile: Data?
    private var encryptedNickname: Data?
    private var encryptedSession: Data?
    @Attribute(.externalStorage) private var encryptedAvatar: Data?

    init(studentID: String, phoneNumber: String? = nil) {
        self.studentID = studentID
        self.phoneNumber = phoneNumber
    }

    enum LoginError: Error {
        case passwordRequired
    }

    private static func find(studentID: String, in context: ModelContext) throws -> WUSTAccount? {
        var query = FetchDescriptor<WUSTAccount>(
            predicate: #Predicate { $0.studentID == studentID }
        )
        query.fetchLimit = 1
        return try context.fetch(query).first
    }

    @MainActor
    static func cachedProfile(studentID: String, in context: ModelContext) throws -> StudentProfile? {
        guard let encryptedProfile = try find(studentID: studentID, in: context)?.encryptedProfile else {
            return nil
        }
        let data = try AccountDataVault.open(encryptedProfile, authenticating: profileIdentity(studentID))
        return try JSONDecoder().decode(StudentProfile.self, from: data)
    }

    static func cachedNickname(studentID: String, in context: ModelContext) throws -> String? {
        guard let data = try find(studentID: studentID, in: context)?.encryptedNickname else { return nil }
        let plaintext = try AccountDataVault.open(data, authenticating: Data("student-nickname:\(studentID)".utf8))
        return try JSONDecoder().decode(String.self, from: plaintext)
    }

    static func cacheNickname(_ nickname: String?, studentID: String, in context: ModelContext) throws {
        guard let account = try find(studentID: studentID, in: context) else { return }
        account.encryptedNickname = try nickname.map {
            try AccountDataVault.seal(
                JSONEncoder().encode($0), authenticating: Data("student-nickname:\(studentID)".utf8)
            )
        }
        try save(in: context)
    }

    @MainActor
    func restoredPresentation() -> (student: StudentProfile, avatar: Data?) {
        let fallback = StudentProfile(studentID: studentID)
        guard encryptedProfile != nil || encryptedAvatar != nil else { return (fallback, nil) }
        // The caller has already selected the account. Damaged fields fail independently.
        return (try? AccountDataVault.withReader { open in
            let profile = encryptedProfile.flatMap { data -> StudentProfile? in
                guard let bytes = try? open(data, Self.profileIdentity(studentID)),
                      let decoded = try? JSONDecoder().decode(StudentProfile.self, from: bytes),
                      decoded.studentID == studentID else { return nil }
                return decoded
            }
            let avatar = encryptedAvatar.flatMap { try? open($0, Self.avatarIdentity(studentID)) }
            return (profile ?? fallback, avatar)
        }) ?? (fallback, nil)
    }

    // Keep distinct cookie jars inside the existing account-bound ciphertext.
    struct SessionSnapshot: Codable, Equatable {
        var campus: [CampusCookie] = []
        var personal: [CampusCookie] = []
        var loginUserAgent: String?
        var personalUserAgent: String?

        static func capture(from client: WUSTLoginClient) async throws -> Self {
            let agent = await client.schoolLoginUserAgent
            let cookies = try await client.withSchoolSession { session in
                (session.configuration.httpCookieStorage?.cookies ?? []).compactMap(CampusCookie.init)
            }
            return Self(campus: cookies, loginUserAgent: agent)
        }

        static func decode(_ data: Data) throws -> Self {
            let decoder = JSONDecoder()
            if let legacy = try? decoder.decode([CampusCookie].self, from: data) {
                return Self(campus: legacy)
            }
            return try decoder.decode(Self.self, from: data)
        }
    }

    static func sessionSnapshot(studentID: String, in context: ModelContext) throws -> SessionSnapshot {
        guard let data = try find(studentID: studentID, in: context)?.encryptedSession else { return .init() }
        return try SessionSnapshot.decode(AccountDataVault.open(data, authenticating: sessionIdentity(studentID)))
    }

    static func cachedSession(studentID: String, in context: ModelContext) throws -> [CampusCookie] {
        try sessionSnapshot(studentID: studentID, in: context).campus
    }

    static func hasSavedPassword(studentID: String, in context: ModelContext) throws -> Bool {
        try find(studentID: studentID, in: context)?.encryptedPassword?.isEmpty == false
    }

    static func savedPassword(studentID: String, in context: ModelContext) throws -> String? {
        guard let data = try find(studentID: studentID, in: context)?.encryptedPassword else { return nil }
        return try AccountPasswordVault.decrypt(data, studentID: studentID)
    }

    static func clearSignIn(studentID: String, in context: ModelContext, explicitLogout: Bool = true) throws {
        if let account = try find(studentID: studentID, in: context) {
            account.encryptedSession = nil
            try save(in: context)
        }
        let card = CampusCardSync(studentID: studentID)
        if explicitLogout && card.explicitlySignedOut {
            try card.clearMeters()
            return
        }
        for history in (try? MeterHistory.read(studentID)) ?? [] {
            history.reminder?.cancel()
        }
    }

    static func cloudAccount(studentID: String, in context: ModelContext) throws -> CloudAccount? {
        guard let date = try find(studentID: studentID, in: context)?.lastLoginAt else { return nil }
        return CloudAccount(studentID: studentID, lastLoginAt: date)
    }

    static func cacheSession(_ cookies: [CampusCookie], personal: [CampusCookie] = [], studentID: String, in context: ModelContext) throws {
        try cacheSessionSnapshot(.init(campus: cookies, personal: personal), studentID: studentID, in: context)
    }

    static func cacheSessionSnapshot(_ value: SessionSnapshot, studentID: String, in context: ModelContext) throws {
        guard let account = try find(studentID: studentID, in: context) else { return }
        account.encryptedSession = try sealSession(value, studentID: studentID)
        try save(in: context)
    }

    private static func sealSession(_ value: SessionSnapshot, studentID: String) throws -> Data? {
        var snapshot = value
        snapshot.personal = snapshot.personal.filter(\.isSchoolAuthenticationCookie)
        guard !snapshot.campus.isEmpty || !snapshot.personal.isEmpty else { return nil }
        return try AccountDataVault.seal(JSONEncoder().encode(snapshot), authenticating: sessionIdentity(studentID))
    }

    @MainActor
    static func recordLogin(profile: StudentProfile, password: String?, allowPasswordless: Bool = false,
                            session: SessionSnapshot? = nil, in context: ModelContext) throws -> Data? {
        let studentID = profile.studentID
        let existingAccount = try find(studentID: studentID, in: context)
        let account = existingAccount ?? WUSTAccount(studentID: studentID)

        let passwordToSave = try password.map { try AccountPasswordVault.encrypt($0, studentID: studentID) }
        if passwordToSave == nil && !allowPasswordless {
            guard let encryptedPassword = account.encryptedPassword,
                  (try? AccountPasswordVault.decrypt(encryptedPassword, studentID: studentID)) != nil else {
                throw LoginError.passwordRequired
            }
        }
        let encryptedSession = try session.flatMap { try sealSession($0, studentID: studentID) }
        let profileData = try JSONEncoder().encode(profile)
        let encryptedProfile = try AccountDataVault.seal(profileData, authenticating: profileIdentity(studentID))
        let avatar = account.encryptedAvatar.flatMap {
            try? AccountDataVault.open($0, authenticating: avatarIdentity(studentID))
        }

        // Demo mode bypasses recordLogin. Commit the password change with the real login
        // so a failed account switch rolls back both changes.
        let others = FetchDescriptor<WUSTAccount>(predicate: #Predicate { $0.studentID != studentID })
        let previousAccounts = try context.fetch(others)
        for previous in previousAccounts {
            if previous.encryptedPassword != nil { previous.encryptedPassword = nil }
            if previous.encryptedSession != nil { previous.encryptedSession = nil }
        }
        if let passwordToSave { account.encryptedPassword = passwordToSave }
        account.encryptedSession = encryptedSession
        account.encryptedProfile = encryptedProfile
        account.lastLoginAt = .now
        if existingAccount == nil { context.insert(account) }
        try save(in: context)
        // Only a committed real account switch invalidates local platform sessions.
        // Synced items belong to the other account across all its devices.
        for previous in previousAccounts {
            let card = CampusCardSync(studentID: previous.studentID)
            try? card.clearMeters()
            try? card.clearDevice()
            let previousSync = LearningSync(studentID: previous.studentID)
            try? previousSync.clearDeviceLogin(.welearn)
            try? previousSync.removeLegacyZhihuishuLocalPassword()
            try? previousSync.clearDeviceLogin(.pta)
            try? PTATaskCache(studentID: previous.studentID).clear()
            if !previousSync.syncsPTA { try? PTASessionStore(studentID: previous.studentID).remove() }
            let educg = EducgSessionStore(studentID: previous.studentID)
            if LearningSync(studentID: previous.studentID).syncsEducg {
                try? previousSync.clearDeviceLogin(.educg)
            } else {
                try? educg.remove()
            }
            let store = LearningSessionStore<WeLearnSessionSnapshot>(service: "welearn", studentID: previous.studentID)
            if !store.sync.enabled { _ = store.deleteSnapshot() }
        }
        if let password {
            try? LearningSync(studentID: studentID).save(.chaoxing, account: studentID, password: password)
        }
        return avatar
    }

    @MainActor
    static func cacheAvatar(_ data: Data?, studentID: String, in context: ModelContext) throws {
        guard let account = try find(studentID: studentID, in: context) else { return }
        let identity = avatarIdentity(studentID)
        let cachedData = account.encryptedAvatar.flatMap { try? AccountDataVault.open($0, authenticating: identity) }
        guard data != cachedData || (data == nil && account.encryptedAvatar != nil) else { return }
        account.encryptedAvatar = try data.map { try AccountDataVault.seal($0, authenticating: identity) }
        try save(in: context)
    }

    private static func profileIdentity(_ studentID: String) -> Data {
        Data("student-profile:\(studentID)".utf8)
    }

    private static func avatarIdentity(_ studentID: String) -> Data {
        Data("student-avatar:\(studentID)".utf8)
    }

    private static func sessionIdentity(_ studentID: String) -> Data {
        Data("campus-session:\(studentID)".utf8)
    }

    private static func save(in context: ModelContext) throws {
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }
}
