import SwiftUI

extension Text {
    /// 只对最终显示的数字文本应用过渡，不把动画传给卡片或列表。
    func rollingValue() -> some View {
        RollingValue(text: self)
    }
}

private struct RollingValue: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let text: Text

    var body: some View {
        text.monospacedDigit()
            .contentTransition(reduceMotion ? .identity : .numericText())
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: text)
    }
}
