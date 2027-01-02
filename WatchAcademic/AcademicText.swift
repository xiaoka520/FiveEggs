import Foundation

/// 去掉首尾空白，空串视为 nil；String 与 String? 都能直接传入
func academicText(_ value: String?) -> String? {
    guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
    return trimmed
}
