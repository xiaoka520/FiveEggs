import SwiftUI

/// 课程配色：同一学期里按课程名依次取色，尽量不撞色；切换周次颜色不变
struct CourseTint {
    let hue: Double

    init(name: String, order: [String: Int]) {
        let index = order[name] ?? Self.stableHash(name)
        hue = Self.hues[index % Self.hues.count]
    }

    static func order(for names: [String]) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: Set(names).sorted().enumerated().map { ($1, $0) })
    }

    func fill(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(hue: hue, saturation: 0.40, brightness: 0.30)
            : Color(hue: hue, saturation: 0.16, brightness: 0.97)
    }

    func text(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(hue: hue, saturation: 0.18, brightness: 0.97)
            : Color(hue: hue, saturation: 0.80, brightness: 0.38)
    }

    func dot(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(hue: hue, saturation: 0.45, brightness: 0.90)
            : Color(hue: hue, saturation: 0.60, brightness: 0.75)
    }

    /// 相邻两项色相差得远，前几门课不会挨着撞色
    private static let hues: [Double] = [0.58, 0.07, 0.38, 0.85, 0.13, 0.50, 0.97, 0.68, 0.27, 0.92, 0.45, 0.76]

    /// FNV-1a。`hashValue` 每次启动都会变，颜色需要稳定
    private static func stableHash(_ string: String) -> Int {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in string.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }
        return Int(hash % 1_000_003)
    }
}
