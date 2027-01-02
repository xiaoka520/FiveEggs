import Foundation

nonisolated enum MeterKind {
    case lighting, airConditioner, unknown

    init(_ address: String?) {
        let text = address ?? ""
        switch (text.contains("空调"), text.contains("照明")) {
        case (true, false) where !text.contains("非空调"): self = .airConditioner
        case (false, true) where !text.contains("非照明"): self = .lighting
        default: self = .unknown
        }
    }

    static func remainingDays(until depletion: Date, now: Date = .now) -> Int {
        Int(exactly: max(0, depletion.timeIntervalSince(now) / 86400).rounded(.down)) ?? 0
    }
}
