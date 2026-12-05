
import SwiftUI

/// 像系统闹钟的滚轮那样换数字：旧数字贴着上沿转走，新数字从下沿转上来；往回翻时方向相反。
///
/// - 数字固定占两位数字的宽，个位数居中。换数字时，旁边的“第”“周”“月”“日”不会挪位置。
/// - `order` 决定往哪边滚：变大往上滚，变小往下滚。往后翻一周时日期可能从 29 变成 6，
///   数字变小了，但周次在变大，所以照样往上滚。不传 `order` 就按数字本身比较。
/// - 连着点几下时，滚轮一格接一格地转过去。
struct RollingNumber: View {
    private let value: Int
    private let order: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 滚轮最后要停的那一格；`position` 带着动画转过去
    @State private var target = 0
    @State private var position = 0.0
    /// 每一格上印的数字，只留停点附近的几格
    @State private var faces: [Int: Int]

    init<Value: BinaryInteger>(_ value: Value, order: Int? = nil) {
        let number = Int(value)
        self.value = number
        self.order = order ?? number
        _faces = State(initialValue: [0: number])
    }

    var body: some View {
        RollingNumberWheel(position: position, faces: faces)
            .onChange(of: Reading(value: value, order: order)) { old, new in
                roll(from: old, to: new)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "\(value)"))
    }

    private func roll(from old: Reading, to new: Reading) {
        guard new.value != old.value else { return }
        let forward = new.order == old.order ? new.value > old.value : new.order > old.order

        target += forward ? 1 : -1
        faces[target] = new.value
        faces = faces.filter { abs($0.key - target) <= 8 }

        withAnimation(reduceMotion ? nil : .smooth(duration: 0.45)) {
            position = Double(target)
        }
    }

    private struct Reading: Equatable {
        let value: Int
        let order: Int
    }
}

/// 把滚轮看成横放的四棱柱：转一格时，上面那一面贴着上沿压扁、变淡，
/// 下面那一面贴着下沿展开，两面始终共用中间那条棱。
private struct RollingNumberWheel: View, Animatable {
    var position: Double
    let faces: [Int: Int]

    nonisolated var animatableData: Double {
        get { position }
        set { position = newValue }
    }

    var body: some View {
        let base = position.rounded(.down)
        let turn = (position - base) * .pi / 2
        // 上面那一面还露出的高度比例：0° 时全露，45° 时一半，90° 时转没了
        let upper = (1 + cos(turn) - sin(turn)) / 2

        // 用“00”撑出两位数字的宽度，数字变成一位数时旁边的字也不动
        Text(verbatim: "00")
            .hidden()
            .overlay {
                ZStack {
                    face(faces[Int(base)], visible: upper, anchor: .top)
                        .opacity(cos(turn))
                    face(faces[Int(base) + 1], visible: 1 - upper, anchor: .bottom)
                        .opacity(sin(turn))
                }
            }
            .monospacedDigit()
            .lineLimit(1)
    }

    private func face(_ number: Int?, visible: Double, anchor: UnitPoint) -> some View {
        let height = max(visible, 0.001)
        return Text(verbatim: number.map { "\($0)" } ?? "")
            .fixedSize()
            .contentTransition(.identity)
            // 转到边上的面除了变矮，也稍微收窄一点，更像真的滚轮
            .scaleEffect(x: 0.88 + 0.12 * height, y: height, anchor: anchor)
    }
}
