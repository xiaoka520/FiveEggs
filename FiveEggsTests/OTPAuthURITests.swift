//
//  OTPAuthURITests.swift
//  FiveEggsTests
//

import Foundation
import Testing
import WUSTFoundation
@testable import FiveEggs

struct OTPAuthURITests {
    /// RFC 4648 test vectors (no padding).
    @Test func base32MatchesRFC4648Vectors() {
        #expect(OTPAuthURI.base32(Data()) == "")
        #expect(OTPAuthURI.base32(Data("f".utf8)) == "MY")
        #expect(OTPAuthURI.base32(Data("fo".utf8)) == "MZXQ")
        #expect(OTPAuthURI.base32(Data("foo".utf8)) == "MZXW6")
        #expect(OTPAuthURI.base32(Data("foob".utf8)) == "MZXW6YQ")
        #expect(OTPAuthURI.base32(Data("fooba".utf8)) == "MZXW6YTB")
        #expect(OTPAuthURI.base32(Data("foobar".utf8)) == "MZXW6YTBOI")
    }

    @Test func base32RoundTripsThroughWUSTFoundationDecoder() throws {
        let seed = Data((0..<20).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 11) })
        let encoded = OTPAuthURI.base32(seed)
        let secret = try OTPURIImporter.parse("otpauth://totp/x?secret=\(encoded)")
        #expect(secret.seed == seed)
    }

    @Test func standardURIRoundTripsThroughWUSTFoundationParser() throws {
        let secret = try OTPSecret(
            seed: Data("foobar".utf8),
            issuer: "武汉科技大学",
            accountLabel: "student@example.com"
        )
        let uri = try #require(OTPAuthURI.standard(secret))
        let parsed = try OTPURIImporter.parse(uri)
        #expect(parsed.seed == secret.seed)
        #expect(parsed.parameters == secret.parameters)
        #expect(parsed.issuer == "武汉科技大学")
        #expect(parsed.accountLabel == "student@example.com")
    }

    @Test func nonDefaultParametersArePreserved() throws {
        let secret = try OTPSecret(
            seed: Data("foobar".utf8),
            parameters: TOTPParameters(digits: 8, period: 60, algorithm: .sha256),
            issuer: "WUST",
            accountLabel: "100000000000"
        )
        let parsed = try OTPURIImporter.parse(try #require(OTPAuthURI.standard(secret)))
        #expect(parsed.parameters.digits == 8)
        #expect(parsed.parameters.period == 60)
        #expect(parsed.parameters.algorithm == .sha256)
    }

    @Test func applePasswordsURLUsesAppleSchemeAndTheSchoolSite() throws {
        // The school's QR carries `WUST` as issuer, which the Passwords app cannot match to a
        // saved credential; the link must name the identity provider host and the student ID.
        let secret = try OTPSecret(seed: Data("foobar".utf8), issuer: "WUST", accountLabel: "1000")
        let url = try #require(OTPAuthURI.applePasswords(secret, account: "100000000000"))
        #expect(url.scheme == "apple-otpauth")
        #expect(url.host == "totp")
        let parsed = try OTPURIImporter.parse(url.absoluteString.replacingOccurrences(of: "apple-otpauth:", with: "otpauth:"))
        #expect(parsed.seed == secret.seed)
        #expect(parsed.issuer == "auth.wust.edu.cn")
        #expect(parsed.accountLabel == "100000000000")
    }

    @Test func applePasswordsURLFallsBackToTheTokensOwnLabelWithoutAnAccount() throws {
        let secret = try OTPSecret(seed: Data("foobar".utf8), issuer: "WUST", accountLabel: "1000")
        let parsed = try OTPURIImporter.parse(try #require(OTPAuthURI.standard(secret)))
        #expect(parsed.accountLabel == "1000")
        let url = try #require(OTPAuthURI.applePasswords(secret, account: ""))
        #expect(url.absoluteString.contains("/auth.wust.edu.cn:1000?"))
    }

    @Test func missingIssuerYieldsAccountOnlyLabel() throws {
        let secret = try OTPSecret(seed: Data("foobar".utf8), accountLabel: "1000")
        let uri = try #require(OTPAuthURI.standard(secret))
        #expect(uri.hasPrefix("otpauth://totp/1000?"))
        #expect(!uri.contains("issuer="))
        let parsed = try OTPURIImporter.parse(uri)
        #expect(parsed.issuer == nil)
        #expect(parsed.accountLabel == "1000")
    }
}
