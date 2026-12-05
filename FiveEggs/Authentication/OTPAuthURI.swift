import Foundation
import WUSTFoundation

/// Builds the standard `otpauth://totp/…` key URI (the Google Authenticator key format) from a
/// decoded token, so it can be handed to an authenticator or to the system Passwords app.
///
/// The URI carries the seed, so it is treated like the secret itself: never logged, never
/// persisted; it exists only long enough to be opened.
enum OTPAuthURI {
    /// The school's identity provider host. The Passwords app uses the issuer to suggest the
    /// credential a new verification code should attach to, so it must be the site's domain
    /// rather than the display name the school's QR carries (`WUST`).
    static let issuerDomain = "auth.wust.edu.cn"

    /// Standard key URI for the token, or nil when its parameters cannot be expressed
    /// (period is always integral here; the check only guards against a malformed record).
    static func standard(_ secret: OTPSecret) -> String? {
        // The Apple-specific scheme is identical apart from the prefix, so one builder serves both.
        uri(secret, scheme: "otpauth")
    }

    /// `apple-otpauth:` variant. iOS 18 / macOS 15 open it in the Passwords app, which prompts
    /// the user to pick the credential to attach the verification code to.
    ///
    /// Issuer and account are overridden so the suggestion lands on the school's identity
    /// provider entry for this student (`auth.wust.edu.cn` + student ID) when one is saved.
    static func applePasswords(_ secret: OTPSecret, account: String) -> URL? {
        // An empty `account` falls back to the token's own label instead of dropping it, so the
        // suggestion still identifies the student even when no school entry is saved.
        let resolvedAccount = account.isEmpty ? secret.accountLabel : account
        let attributed = (try? OTPSecret(seed: secret.seed, parameters: secret.parameters,
                                         issuer: issuerDomain, accountLabel: resolvedAccount)) ?? secret
        return uri(attributed, scheme: "apple-otpauth").flatMap(URL.init(string:))
    }

    private static func uri(_ secret: OTPSecret, scheme: String) -> String? {
        guard let period = TOTPParameters.periodSeconds(secret.parameters.period) else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.host = "totp"
        // Label: `<issuer>:<account>` per the key URI format. The issuer is repeated as a query
        // parameter because some authenticators read it only from there.
        let issuer = secret.issuer ?? ""
        let account = secret.accountLabel ?? ""
        let label = issuer.isEmpty ? account : (account.isEmpty ? issuer : "\(issuer):\(account)")
        components.path = label.isEmpty ? "" : "/" + label
        components.queryItems = [
            .init(name: "secret", value: base32(secret.seed)),
            .init(name: "issuer", value: issuer.isEmpty ? nil : issuer),
            .init(name: "digits", value: String(secret.parameters.digits)),
            .init(name: "period", value: String(period)),
        ].compactMap { $0 }
        // The three algorithms map one-to-one onto the RFC 6238 names.
        components.queryItems?.append(.init(name: "algorithm", value: secret.parameters.algorithm.rawValue))
        return components.url?.absoluteString
    }

    /// RFC 4648 base32 without padding (the form every authenticator accepts; the decoder
    /// in WUSTFoundation tolerates the missing `=`).
    static func base32(_ data: Data) -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var output = ""
        output.reserveCapacity((data.count * 8 + 4) / 5)
        var buffer: UInt64 = 0
        var bits = 0
        for byte in data {
            buffer = (buffer << 8) | UInt64(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                output.append(alphabet[Int((buffer >> bits) & 0x1f)])
            }
        }
        if bits > 0 { output.append(alphabet[Int((buffer << (5 - bits)) & 0x1f)]) }
        return output
    }
}
