import CryptoKit
import Foundation

/// Local to this installation. Only credential submissions reserve a slot.
/// Session restoration and service ticket exchanges never consume one.
@MainActor
struct SilentLoginCooldown {
    struct Paused: LocalizedError {
        var errorDescription: String? { String(localized: "自动登录已暂停，请稍后再试。") }
    }

    private let key: String
    private let defaults: UserDefaults
    private static let duration: TimeInterval = 5 * 60

    init(studentID: String, defaults: UserDefaults = .standard) {
        key = "campus.silentLogin.v1." + Data(SHA256.hash(data: Data(studentID.utf8))).base64EncodedString()
        self.defaults = defaults
    }

    var pausedUntil: Date? { defaults.object(forKey: key) as? Date }

    func reserve(now: Date = .now) throws {
        if let until = pausedUntil, until > now {
            throw Paused()
        }
        // Write before the first suspension. The app may be killed before the reply.
        pause(now: now)
    }

    func pause(now: Date = .now) {
        defaults.set(now.addingTimeInterval(Self.duration), forKey: key)
    }
}
