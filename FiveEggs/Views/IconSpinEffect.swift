import SwiftUI

enum IconSpinEffect: String, CaseIterable {
    case peek = "蛋仔探头"
    case ripple = "水上漂"
    case fan = "彩页折扇"
    case record = "黑胶唱片"

    var duration: TimeInterval { self == .peek ? 1.6 : 0.95 }
}

/// 只在松手或点按加速时触发，之后复用图标的物理时钟，让收尾不受瞬时转速影响。
struct IconSpinBurst {
    let direction: Double
    let strength: Double
    var progress = 0.0

    init?(speed: Double) {
        guard abs(speed) > 1_050 else { return nil }
        direction = speed < 0 ? -1 : 1
        strength = 0.75 + 0.25 * min(1, (abs(speed) - 1_050) / 900)
    }
}

struct IconSpinPresentation: ViewModifier {
    let effect: IconSpinEffect
    let burst: IconSpinBurst?
    let size: CGFloat

    func body(content: Content) -> some View {
        let t = burst?.progress ?? 0
        let strength = burst?.strength ?? 0
        let direction = burst?.direction ?? 1
        let slide = effect == .record ? pulse(t) * strength * direction : 0
        let jump = effect == .ripple ? bounce(t) * strength : 0
        content
            .offset(x: -size * 0.2 * slide, y: -size * 0.11 * jump)
            .background {
                if let burst {
                    // 所有位移以 100 点图标为基准，不扩大列表行和手势区域。
                    ZStack {
                        switch effect {
                        case .peek:
                            eggs(t, strength: strength)
                        case .ripple:
                            ripples(t, strength: strength)
                        case .fan:
                            fan(t, strength: strength)
                        case .record:
                            record(t, travel: abs(slide))
                        }
                    }
                    .frame(width: 100, height: 100)
                    .scaleEffect(x: burst.direction * size / 100, y: size / 100)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
    }

    /// 前段弹出，中间稍停，末段收回。
    private func pulse(_ t: Double, rise: Double = 0.28, fall: Double = 0.34) -> Double {
        let x = min(1, max(0, min(t / rise, (1 - t) / fall)))
        return x * x * (3 - 2 * x)
    }

    private func bounce(_ t: Double) -> Double {
        if t < 0.56 {
            let x = t / 0.56
            return 4 * x * (1 - x)
        }
        let x = (t - 0.56) / 0.44
        return 1.45 * x * (1 - x)
    }

    private func eggs(_ t: Double, strength: Double) -> some View {
        ForEach(0..<2, id: \.self) { index in
            let first = index == 0
            let side = first ? 1.0 : -1.0
            // 两颗蛋错开约 0.1 秒，快速探头后共同停留约 0.9 秒。
            let phase = (t - (first ? 0 : 0.06)) / 0.94
            let amount = pulse(phase, rise: 0.14, fall: 0.20)
            let hop = sin(phase * .pi * 3) * amount
            EggBuddy(warm: first, winking: first && (0.28...0.48).contains(phase))
                .scaleEffect(amount * (first ? 1 : 0.88))
                .rotationEffect(.degrees(side * (18 * amount + 9 * hop)))
                .offset(x: side * (28 + (38 + 13 * strength) * amount),
                        y: (first ? -12 : 14) * amount - 10 * hop)
        }
    }

    private func ripples(_ t: Double, strength: Double) -> some View {
        ZStack {
            ForEach(0..<3, id: \.self) { i in
                let p = i == 2 ? (t - 0.56) / 0.44 : (t - Double(i) * 0.12) / 0.78
                if p > 0 && p < 1 {
                    let spread = 1 - (1 - p) * (1 - p)
                    let width = (43 + (i == 2 ? 105 : 168) * spread) * strength
                    Ellipse()
                        .fill(LinearGradient(colors: [.blue.opacity(0.04), .cyan.opacity(0.17)],
                                             startPoint: .top, endPoint: .bottom))
                        .overlay {
                            Ellipse().stroke(
                                LinearGradient(colors: [.blue, .cyan, .white, .cyan, .blue],
                                               startPoint: .leading, endPoint: .trailing),
                                lineWidth: 2.2 - p * 1.6
                            )
                        }
                        .frame(width: width, height: width * 0.18)
                        .opacity(min(1, p * 10) * (1 - p * p))
                }
            }
            ForEach(0..<6, id: \.self) { i in
                let p = min(1, max(0, t * 1.65 - Double(i % 3) * 0.08))
                let side = i < 3 ? 1.0 : -1.0
                let height = [36.0, 56, 20, 53, 21, 40][i]
                let reach = [36.0, 57, 72, 41, 48, 70][i]
                Ellipse()
                    .fill(LinearGradient(colors: [.white, .cyan, .blue], startPoint: .top, endPoint: .bottom))
                    .frame(width: i.isMultiple(of: 2) ? 4 : 5, height: 7)
                    .scaleEffect(sin(p * .pi))
                    .rotationEffect(.degrees(side * (25 + 135 * p)))
                    .offset(x: side * (36 + p * reach * strength),
                            y: -4 * height * p * (1 - p))
            }
        }
        .offset(y: 54)
    }

    private func fan(_ t: Double, strength: Double) -> some View {
        let colors: [Color] = [.indigo, .mint, .orange, .pink]
        return ForEach(0..<4, id: \.self) { index in
            let position = [-2.0, 2, -1, 1][index]
            // 从内到外错开弹出，回收时先合拢外侧两张。
            let delay = abs(position) == 2 ? 0.08 : 0.0
            let phase = (t - delay) / (1 - 2 * delay)
            let opening = pulse(phase) * strength
            let flex = sin(phase * .pi * 3) * opening
            let color = colors[index]
            let card = RoundedRectangle(cornerRadius: 18, style: .continuous)
            card.fill(color.gradient)
                .overlay { card.strokeBorder(.white.opacity(0.38), lineWidth: 1) }
                .frame(width: 78, height: 84)
                .shadow(color: .black.opacity(0.22), radius: 3, y: 2)
                .rotationEffect(.degrees(position * (14 * opening + 2.5 * flex)))
                .offset(x: position * 23 * opening, y: abs(position) * 4 * opening - flex * 3)
                .opacity(min(1, opening * 4))
        }
    }

    private func record(_ t: Double, travel: Double) -> some View {
        ZStack {
            Circle().fill(Color(white: 0.065))
            ForEach(0..<9, id: \.self) { i in
                Circle().inset(by: CGFloat(i) * 2.5 + 2)
                    .stroke(.white.opacity(i.isMultiple(of: 3) ? 0.24 : 0.12), lineWidth: 0.7)
            }
            Circle().fill(AngularGradient(
                colors: [.clear, .white.opacity(0.32), .clear, .clear, .clear,
                         .white.opacity(0.32), .clear, .clear, .clear], center: .center
            ))
            Circle().strokeBorder(.white.opacity(0.3), lineWidth: 1)
            Circle().fill(.orange.gradient).frame(width: 34, height: 34)
            Circle().stroke(.white.opacity(0.55), lineWidth: 0.6).frame(width: 29, height: 29)
            Circle().fill(.black).frame(width: 6, height: 6)
            Circle().fill(.white.opacity(0.85)).frame(width: 4, height: 4).offset(y: -11)
        }
        .frame(width: 90, height: 90)
        .rotationEffect(.degrees(t * 315))
        .offset(x: 53 * travel, y: -4 * travel)
        .opacity(min(1, travel * 4))
    }
}

/// 侧面探出的两颗蛋沿用图标的奶油色、圆眼和腮红，缩小后也能看清表情。
private struct EggBuddy: View {
    let warm: Bool
    let winking: Bool

    var body: some View {
        Canvas { context, _ in
            let shell = Path { path in
                path.move(to: CGPoint(x: 18, y: 1))
                path.addCurve(to: CGPoint(x: 35, y: 24), control1: CGPoint(x: 27, y: 1), control2: CGPoint(x: 35, y: 15))
                path.addCurve(to: CGPoint(x: 1, y: 24), control1: CGPoint(x: 35, y: 45), control2: CGPoint(x: 1, y: 45))
                path.addCurve(to: CGPoint(x: 18, y: 1), control1: CGPoint(x: 1, y: 15), control2: CGPoint(x: 9, y: 1))
            }
            let base = warm ? Color(red: 1, green: 0.69, blue: 0.35) : Color(red: 1, green: 0.83, blue: 0.73)
            context.fill(shell, with: .radialGradient(Gradient(colors: [.white, base]),
                         center: CGPoint(x: 11, y: 9), startRadius: 0, endRadius: 31))
            context.stroke(shell, with: .color(.white.opacity(0.55)), lineWidth: 1)
            context.fill(Path(ellipseIn: CGRect(x: 11, y: 6, width: 4, height: 6)), with: .color(.white.opacity(0.88)))
            let ink = GraphicsContext.Shading.color(Color(red: 0.34, green: 0.15, blue: 0.1))
            for x in [11.0, 25.0] {
                context.fill(Path(ellipseIn: CGRect(x: x - 3, y: 25, width: 6, height: 3.8)),
                             with: .color(.pink.opacity(0.32)))
                if winking && x > 18 {
                    let wink = Path { path in
                        path.move(to: CGPoint(x: x + 1.5, y: 18))
                        path.addLine(to: CGPoint(x: x - 1.5, y: 20))
                        path.addLine(to: CGPoint(x: x + 1.5, y: 22))
                    }
                    context.stroke(wink, with: ink, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                } else {
                    context.fill(Path(ellipseIn: CGRect(x: x - 1.6, y: 17.5, width: 3.2, height: 5)), with: ink)
                }
            }
            let mouth = Path { path in
                path.move(to: CGPoint(x: 15.5, y: 23))
                path.addQuadCurve(to: CGPoint(x: 20.5, y: 23), control: CGPoint(x: 18, y: 28))
            }
            context.stroke(mouth, with: ink, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
        }
        .frame(width: 36, height: 41)
        .shadow(color: .brown.opacity(0.2), radius: 1.5, y: 1)
    }
}
