import Foundation
import WUSTFoundation

/// Retain one time step's code, never the keychain secret. Re-read at each boundary.
nonisolated struct OTPReading: Sendable {
    let code: String
    let period: Int
    private let step: Int

    init(secret: OTPSecret, at date: Date) throws {
        code = try secret.code(at: date)
        period = Int(secret.parameters.period)
        step = Int(date.timeIntervalSince1970) / period
    }

    var expiresAt: Date {
        Date(timeIntervalSince1970: TimeInterval((step + 1) * period))
    }

    func remaining(at date: Date) -> Int? {
        let seconds = Int(date.timeIntervalSince1970)
        guard seconds / period == step else { return nil }
        return period - seconds % period
    }
}
