import SwiftUI

/// The view receives only the current display value. It never handles the OTP seed.
struct TokenPresentation {
    let code: String?
    let period: Int
    let expiresAt: Date?
    let authenticating: Bool
    let symbol: String
    var isDemo = false

    var visible: Bool { code != nil }
    func fraction(at date: Date) -> CGFloat {
        guard let expiresAt else { return 0 }
        return min(1, max(0, expiresAt.timeIntervalSince(date) / Double(max(1, period))))
    }
    var spokenCode: Text {
        guard let code else { return Text("验证码已隐藏") }
        return Text(verbatim: code.map(String.init).joined(separator: " "))
    }
}

/// Both halves use the same slot width. The middle gap belongs to neither digit.
struct TokenDigits: View {
    let token: TokenPresentation
    @ScaledMetric(relativeTo: .largeTitle) private var digitSize: CGFloat = 46

    var body: some View {
        let size = min(62, digitSize)
        let digits = token.code.map { Array($0) }
        let count = digits?.count ?? 6
        GeometryReader { proxy in
            let slot: CGFloat = 0.71
            let gap: CGFloat = 0.33
            let unit = max(1, min(size, proxy.size.width / (CGFloat(count) * slot + gap)))
            let diameter = (unit * 0.32).rounded()
            HStack(spacing: 0) {
                ForEach(0..<count, id: \.self) { position in
                    if position == count / 2 {
                        Color.clear.frame(width: unit * gap)
                    }
                    Group {
                        if let digits {
                            Text(verbatim: String(digits[position]))
                        } else {
                            Circle().frame(width: diameter, height: diameter)
                        }
                    }
                    .frame(width: unit * slot)
                }
            }
            .font(.system(size: unit, weight: .semibold, design: .rounded).monospacedDigit())
            .lineLimit(1)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: max(44, (size * 1.2).rounded(.up)))
        .privacySensitive()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(token.spokenCode)
    }
}
