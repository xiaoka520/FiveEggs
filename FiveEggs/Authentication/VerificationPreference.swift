import SwiftUI
import LocalAuthentication

/// A presentation preference only; never sends a code or changes school capabilities.
enum VerificationPreference: String, CaseIterable, Identifiable {
    case email, sms
    static let storageKey = "defaultVerificationCodeMethod"
    var id: String { rawValue }
    var title: LocalizedStringKey { self == .email ? "邮箱" : "短信" }
    static var current: Self {
        Self(rawValue: UserDefaults.standard.string(forKey: storageKey) ?? "") ?? .sms
    }
}

enum LoginBiometrics {
    static func isEnabled(for studentID: String) -> Bool {
        #if os(macOS)
        false
        #else
        UserDefaults.standard.bool(forKey: "biometricLogin." + studentID)
        #endif
    }
    static func setEnabled(_ enabled: Bool, for studentID: String) {
        UserDefaults.standard.set(enabled, forKey: "biometricLogin." + studentID)
    }

    static var type: LABiometryType {
        let context = LAContext()
        defer { context.invalidate() }
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return context.biometryType
    }
    static var symbol: String {
        switch type {
        case .faceID: "faceid"
        case .touchID: "touchid"
        default: "person.badge.key"
        }
    }
    static var title: String {
        switch type {
        case .faceID: String(localized: "使用 Face ID 登录")
        case .touchID: String(localized: "使用 Touch ID 登录")
        default: String(localized: "使用通行密钥登录")
        }
    }
}
