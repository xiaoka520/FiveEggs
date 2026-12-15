import Foundation
import WUSTFoundation

/// Localize the app’s explanation while preserving any reason supplied by the university.
func campusErrorMessage(_ error: Error) -> String {
    switch error {
    case PasskeyRegistrationError.requestRejected(let endpoint, let code, let reason):
        let message = String(localized: "学校请求失败（\(endpoint)，业务码 \(code)）。")
        return message + (reason.map { " " + $0 } ?? "")
    case PasskeyRegistrationError.unexpectedStatusCode(let status):
        return String(localized: "设备密钥请求失败（HTTP \(status)）。")
    case StudentInfoServiceError.unexpectedStatusCode(let status):
        return String(localized: "学籍信息查询失败（HTTP \(status)）。")
    case StudentInfoParserError.fieldNotFound:
        return String(localized: "学籍信息缺少必要字段。")
    case ZhihuishuCourseError.directoriesFailed(let shared, let flipped):
        return String(localized: "共享课目录读取失败，\(campusErrorMessage(shared))翻转课目录读取失败，\(campusErrorMessage(flipped))")
    case PasskeyRegistrationError.rejected(let code):
        return String(localized: "学校未接受设备密钥请求（业务码 \(code)）。")
    case LocalPasskeyAuthenticator.Failure.storage(let code):
        return String(localized: "系统密钥操作失败（OSStatus \(code)）。")
    case AuthServerLoginError.unexpectedStatusCode(let status):
        return String(localized: "学校认证返回 HTTP \(status)。")
    default:
        return Bundle.main.localizedString(forKey: error.localizedDescription, value: nil, table: nil)
    }
}

extension AutomaticReAuthFailure {
    var displayMessage: String {
        let detail: String = switch stage {
        case .otpNotOffered: String(localized: "学校本次认证未提供 OTP 验证方式。")
        case .secretMissing: String(localized: "当前账号没有可读取的已保存 OTP 密钥。")
        case .secretRead: String(localized: "读取已保存的 OTP 密钥失败。")
        case .selectMethod: String(localized: "切换到学校 OTP 验证方式失败。")
        case .submitOTP: String(localized: "向学校提交自动生成的 OTP 时失败。")
        case .completeLogin: String(localized: "OTP 已通过，但认证回跳或登录会话校验失败。")
        case .rejected: String(localized: "学校未接受自动生成的 OTP，已达到自动尝试上限。")
        @unknown default: localizedDescription
        }
        let reason = cause.map { Bundle.main.localizedString(forKey: $0, value: nil, table: nil) }
        let code = errorCode.map { String(localized: "错误码 \($0)。") }
        return [detail, reason, code].compactMap { $0 }.joined(separator: " ")
    }
}
