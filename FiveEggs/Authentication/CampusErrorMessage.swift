import Foundation
import WUSTFoundation

/// Present only app text and sanitized SDK descriptions.
func campusErrorMessage(_ error: Error) -> String {
    switch error {
    case let failure as WUSTFailure:
        return failure.localizedDescription
    case PasskeyRegistrationError.requestRejected, PasskeyRegistrationError.rejected:
        return WUSTOperation.registerPasskey.failure(for: error).localizedDescription
    case PasskeyRegistrationError.unexpectedStatusCode(let status):
        return String(localized: "设备密钥请求失败（HTTP \(status)）。")
    case StudentInfoServiceError.unexpectedStatusCode(let status):
        return String(localized: "学籍信息查询失败（HTTP \(status)）。")
    case StudentInfoParserError.fieldNotFound:
        return String(localized: "学籍信息缺少必要字段。")
    case ZhihuishuCourseError.directoriesFailed(let shared, let flipped):
        return String(localized: "共享课目录读取失败，\(campusErrorMessage(shared))翻转课目录读取失败，\(campusErrorMessage(flipped))")
    case LocalPasskeyAuthenticator.Failure.storage(let code):
        return String(localized: "系统密钥操作失败（OSStatus \(code)）。")
    case AuthServerLoginError.unexpectedStatusCode(let status):
        return String(localized: "学校认证返回 HTTP \(status)。")
    case is URLError, is DecodingError:
        return WUSTOperation.transport.failure(for: error).localizedDescription
    case let described as LocalizedError:
        guard let message = described.errorDescription else { return String(localized: "暂时无法完成请求。") }
        return Bundle.main.localizedString(forKey: message, value: nil, table: nil)
    default:
        // NSError can contain file URLs, response bodies or debug descriptions.
        return String(localized: "暂时无法完成请求。")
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

nonisolated func campusReadCancelled(_ error: Error) -> Bool {
    if let failure = error as? WUSTFailure, case .network(.cancelled) = failure.reason { return true }
    return error is CancellationError || (error as? URLError)?.code == .cancelled
}

// Export an allowlist, never the message, underlying NSError, field path or request.
nonisolated struct CampusReadReport {
    let code: String
    let summary: String

    init(_ failure: WUSTFailure) {
        code = failure.code.rawValue
        summary = [
            "FiveEggs",
            "operation=\(failure.operation)",
            "code=\(code)",
            "recovery=\(failure.recovery)",
            "id=\(failure.diagnosticID.uuidString)"
        ].joined(separator: "\n")
    }
}
