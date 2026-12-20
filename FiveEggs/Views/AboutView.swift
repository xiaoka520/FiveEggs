//
//  AboutView.swift
//  FiveEggs
//
//  Created by 曹恩铭 on 2026/11/29.
//

import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - 关于

struct AboutView: View {
    private static let repository = URL(string: "https://github.com/xiaoka520/FiveEggs")!

    private var version: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return build.map { "\(short) (\($0))" } ?? short
    }

    var body: some View {
        List {
            header

            Section {
                ExternalLinkRow(
                    Text("项目主页"),
                    destination: Self.repository
                ) {
                    GitHubMark()
                }
                NavigationLink {
                    LicensesView()
                } label: {
                    IconLabel("开源许可", symbol: "checkmark.seal.fill", tint: .green)
                }
            }

            Section {
                NavigationLink {
                    TermsView()
                } label: {
                    IconLabel("用户服务协议", symbol: "doc.text.fill", tint: .orange)
                }
                NavigationLink {
                    PrivacyPolicyView()
                } label: {
                    IconLabel("隐私政策", symbol: "hand.raised.fill", tint: .blue)
                }
            } footer: {
                Text("by Enming Cao")
                    .frame(maxWidth: .infinity)
                    .padding(.top, 28)
            }
        }
        .fiveEggsGroupedList()
        #if os(macOS)
        .frame(maxWidth: 660)
        .frame(maxWidth: .infinity)
        .background(AppPaletteBackground())
        #endif
        .navigationTitle("关于五颗蛋")
        .fiveEggsInlineTitle()
    }

    /// 头部：可以拖着转的 3D 图标，下面是名字、一句话介绍和版本号
    private var header: some View {
        Section {
            VStack(spacing: 0) {
                SpinningAppIcon(size: 104)

                VStack(spacing: 6) {
                    Text("五颗蛋")
                        .font(.system(.title, design: .rounded, weight: .bold))
                    Text("武汉科技大学校园工具")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)

                // 长按可以拷贝，反馈问题时方便
                Text("版本 \(version)")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.fill.tertiary, in: Capsule())
                    .padding(.top, 14)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, 8)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }
}

// MARK: - 开源许可

/// 开源许可：本项目采用 AGPL-3.0，并附带 App Store 分发例外
struct LicensesView: View {
    struct Package {
        let name: String
        let url: URL

        /// 去掉协议头，作为副标题展示
        var displayURL: String {
            (url.host() ?? "") + url.path()
        }
    }

    static let packages: [Package] = [
        Package(name: "WUSTFoundation", url: URL(string: "https://github.com/xiaoka520/WUSTFoundation")!),
        Package(name: "SwiftSoup", url: URL(string: "https://github.com/scinfu/SwiftSoup")!),
    ]

    var body: some View {
        List {
            Section {
                NavigationLink {
                    AGPLLicenseView()
                } label: {
                    IconLabel("GNU Affero General Public License v3.0", symbol: "scroll.fill", tint: .gray)
                }
                NavigationLink {
                    LicenseExceptionView()
                } label: {
                    IconLabel("App Store 分发例外", symbol: "checkmark.shield.fill", tint: .teal)
                }
            } header: {
                Text("五颗蛋")
            } footer: {
                Text("五颗蛋依据 AGPL-3.0 发布。通过 App Store 获取的副本，另适用下列分发例外及 Apple 标准最终用户许可协议。")
            }

            Section("第三方组件") {
                ForEach(Self.packages, id: \.name) { package in
                    ExternalLinkRow(
                        Text(verbatim: package.name),
                        subtitle: package.displayURL,
                        destination: package.url
                    ) {
                        SettingsIcon("shippingbox.fill", tint: .brown)
                    }
                }
            }
        }
        .fiveEggsGroupedList()
        .navigationTitle("开源许可")
        .fiveEggsInlineTitle()
    }
}

// MARK: - 列表行组件

/// 系统设置风格的彩色圆角小图标
struct SettingsIcon: View {
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 29

    private let symbol: String
    private let tint: Color

    init(_ symbol: String, tint: Color) {
        self.symbol = symbol
        self.tint = tint
    }

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: side * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: side, height: side)
            .background((contrast == .increased ? Color.black : tint).gradient, in: RoundedRectangle(cornerRadius: side * 0.26, style: .continuous))
            .accessibilityHidden(true)
    }
}

private struct GitHubMark: View {
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 29

    var body: some View {
        Image("GitHubMark")
            .resizable()
            .scaledToFit()
            .foregroundStyle(.white)
            .frame(width: side * 0.68, height: side * 0.68)
            .frame(width: side, height: side)
            .background(Color.black, in: RoundedRectangle(cornerRadius: side * 0.26))
            .accessibilityHidden(true)
    }
}

/// 小图标 + 标题
struct IconLabel: View {
    private let title: LocalizedStringKey
    private let symbol: String
    private let tint: Color

    init(_ title: LocalizedStringKey, symbol: String, tint: Color) {
        self.title = title
        self.symbol = symbol
        self.tint = tint
    }

    var body: some View {
        #if os(macOS)
        HStack(spacing: 12) {
            SettingsIcon(symbol, tint: tint)
            Text(title)
        }
        .padding(.vertical, 3)
        #else
        Label {
            Text(title)
        } icon: {
            SettingsIcon(symbol, tint: tint)
        }
        #endif
    }
}

/// 打开外部网页的行：文字保持主色（不被 Link 染成强调色），右侧小箭头提示会跳出 App
struct ExternalLinkRow<Icon: View>: View {
    private let title: Text
    private let subtitle: String?
    private let destination: URL
    private let icon: Icon

    init(_ title: Text, subtitle: String? = nil, destination: URL, @ViewBuilder icon: () -> Icon) {
        self.title = title
        self.subtitle = subtitle
        self.destination = destination
        self.icon = icon()
    }

    var body: some View {
        Link(destination: destination) {
            HStack(spacing: 8) {
                #if os(macOS)
                HStack(spacing: 12) {
                    icon
                    linkTitle
                }
                .padding(.vertical, 3)
                #else
                Label { linkTitle } icon: { icon }
                #endif
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .foregroundStyle(.primary)
            .contentShape(Rectangle())
        }
        .accessibilityHint(Text("在浏览器中打开"))
    }
    private var linkTitle: some View {
        VStack(alignment: .leading, spacing: 2) {
            title
            if let subtitle {
                Text(verbatim: subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - 可旋转的 3D 应用图标

/// 仿 Telegram 会员页那颗星：左右拖动可以转它，松手后带着惯性继续转，
/// 慢下来以后被“吸”回正面；轻点图标会朝点的那一侧转一圈。
struct SpinningAppIcon: View {
    var size: CGFloat = 104

    @State private var motion = IconMotion()
    @GestureState private var isDragging = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let artwork: Image? = loadArtwork()
    private static let tapSpeed = 900.0   // 度/秒

    var body: some View {
        TimelineView(.animation(paused: reduceMotion || !motion.isCoasting)) { timeline in
            AppIcon3D(artwork: Self.artwork, size: size, yaw: motion.yaw, pitch: motion.pitch)
                .onChange(of: timeline.date) { _, now in
                    motion.step(to: now)
                }
        }
        .frame(width: size, height: size)
        // 透视放大和地面阴影会超出图标本身，留出余量，顺带把可拖动区域放大一些
        .padding(.horizontal, size * 0.2)
        .padding(.top, size * 0.14)
        .padding(.bottom, size * 0.3)
        .contentShape(Rectangle())
        .onTapGesture { location in
            let center = size * 0.7   // 图标加左右留白后的中线
            motion.spin(by: location.x < center ? -Self.tapSpeed : Self.tapSpeed)
        }
        .gesture(drag)
        .allowsHitTesting(!reduceMotion)
        .onChange(of: reduceMotion) { _, reduced in
            if reduced { motion = IconMotion() }
        }
        .onChange(of: isDragging) { _, dragging in
            if !dragging { motion.endDragIfNeeded() }
        }
        #if !os(visionOS)
        .sensoryFeedback(.impact(weight: .light, intensity: 0.6), trigger: motion.landings)
        #endif
        .task(id: reduceMotion) { await playIntro() }
        .accessibilityHidden(true)
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 6)
            .updating($isDragging) { _, state, _ in state = true }
            .onChanged { motion.dragChanged($0.translation) }
            .onEnded { motion.dragEnded(velocity: $0.velocity) }
    }

    /// 第一次出现时自己转一圈，提示它是能转的；开启“减弱动态效果”时不转
    private func playIntro() async {
        guard !motion.hasPlayedIntro else { return }
        motion.hasPlayedIntro = true
        guard !reduceMotion else { return }
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled else { return }
        motion.spin(by: 760)
    }

    /// 优先用资源目录里名为 AppIconDisplay 的图（建议放一张 1024px 的图标，最清晰），
    /// 没有的话退回系统打包进来的图标，再没有就用登录页的五颗蛋
    private static func loadArtwork() -> Image? {
        #if canImport(UIKit)
        if let image = UIImage(named: "AppIconDisplay") ?? bundledIcon() {
            return Image(uiImage: image)
        }
        return nil
        #elseif canImport(AppKit)
        if let image = NSImage(named: "AppIconDisplay") {
            return Image(nsImage: image)
        }
        return nil
        #else
        return nil
        #endif
    }

    #if canImport(UIKit)
    private static func bundledIcon() -> UIImage? {
        guard let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any],
              let primary = icons["CFBundlePrimaryIcon"] as? [String: Any]
        else { return nil }

        if let name = primary["CFBundleIconName"] as? String, let image = UIImage(named: name) {
            return image
        }
        if let file = (primary["CFBundleIconFiles"] as? [String])?.last {
            return UIImage(named: file)
        }
        return nil
    }
    #endif
}

/// 有厚度的图标：同一张图沿 Z 轴叠成一摞薄片，转到侧面时就能看到边
private struct AppIcon3D: View {
    let artwork: Image?
    let size: CGFloat
    let yaw: Double     // 度
    let pitch: Double   // 度

    private static let perspective: CGFloat = 0.4

    private var thickness: CGFloat { size * 0.075 }
    private var layerCount: Int { Int((thickness / 0.75).rounded()) + 1 }
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: size * 0.2237, style: .continuous)
    }

    var body: some View {
        let yawRadians = yaw * .pi / 180
        let pitchRadians = pitch * .pi / 180
        let facing = cos(yawRadians) * cos(pitchRadians)   // > 0：正面朝着屏幕外
        let glare = sin(yawRadians)
        let rotation = Self.orientation(yaw: yawRadians, pitch: pitchRadians)

        ZStack {
            groundShadow(spread: abs(cos(yawRadians)))
                .zIndex(-1_000)

            ForEach(0..<layerCount, id: \.self) { index in
                let depth = thickness * (CGFloat(index) / CGFloat(layerCount - 1) - 0.5)
                layer(index, facing: facing, glare: glare)
                    .rotation3DEffect(
                        rotation.angle,
                        axis: rotation.axis,
                        anchorZ: -depth,
                        perspective: Self.perspective
                    )
                    // 画家算法：离屏幕更近的薄片画在上面
                    .zIndex(Double(facing >= 0 ? depth : -depth))
            }
        }
        .frame(width: size, height: size)
    }

    @ViewBuilder
    private func layer(_ index: Int, facing: Double, glare: Double) -> some View {
        if index == layerCount - 1 {
            face(mirrored: false, facing: facing, glare: glare)
        } else if index == 0 {
            // 背面先镜像一次，转过去以后看起来才是正的
            face(mirrored: true, facing: facing, glare: -glare)
        } else {
            // 中间的薄片拼成侧边，压暗一点显得有厚度
            artworkView
                .overlay { Color.black.opacity(0.32) }
                .clipShape(shape)
        }
    }

    private func face(mirrored: Bool, facing: Double, glare: Double) -> some View {
        artworkView
            .scaleEffect(x: mirrored ? -1 : 1, y: 1)
            .overlay { Color.black.opacity((1 - abs(facing)) * 0.35) }   // 越侧过去越暗
            .overlay { glareView(glare) }
            .clipShape(shape)
            .overlay { shape.strokeBorder(.white.opacity(0.2), lineWidth: 0.5) }
    }

    private var artworkView: some View {
        Group {
            if let artwork {
                artwork
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            } else {
                ZStack {
                    Color.white
                    Image(systemName: "oval.fill")
                        .resizable()
                        .scaledToFit()
                        .foregroundStyle(.blue)
                        .frame(height: size * 0.3)
                        .padding(.horizontal, size * 0.12)
                }
            }
        }
        .frame(width: size, height: size)
    }

    /// 转动时斜着扫过的一道高光，正对屏幕时完全隐去
    private func glareView(_ tilt: Double) -> some View {
        let x = -tilt * 0.9
        return LinearGradient(
            stops: [
                .init(color: .white.opacity(0), location: 0.3),
                .init(color: .white.opacity(0.5), location: 0.5),
                .init(color: .white.opacity(0), location: 0.7),
            ],
            startPoint: UnitPoint(x: x - 0.3, y: 0),
            endPoint: UnitPoint(x: x + 0.7, y: 1)
        )
        .opacity(min(1, abs(tilt) * 1.4))
        .blendMode(.plusLighter)
    }

    /// 地面上的影子，图标侧过去时跟着变窄
    private func groundShadow(spread: Double) -> some View {
        Ellipse()
            .fill(Color.black.opacity(0.16))
            .frame(width: size * (0.35 + 0.5 * spread), height: size * 0.1)
            .blur(radius: size * 0.06)
            .offset(y: size * 0.62)
    }

    /// 先绕 Y 轴（左右）再绕 X 轴（上下），用四元数合成为一次绕任意轴的旋转。
    /// 拆成两个 rotation3DEffect 的话透视会叠加两次，薄片之间也会错位。
    private static func orientation(
        yaw: Double,
        pitch: Double
    ) -> (angle: Angle, axis: (x: CGFloat, y: CGFloat, z: CGFloat)) {
        let cy = cos(yaw / 2), sy = sin(yaw / 2)
        let cp = cos(pitch / 2), sp = sin(pitch / 2)
        // q = q_pitch ⊗ q_yaw
        let w = cp * cy
        let x = sp * cy
        let y = cp * sy
        let z = sp * sy
        let s = (1 - w * w).squareRoot()
        guard s > 1e-6 else { return (.zero, (x: 0, y: 1, z: 0)) }
        return (
            .radians(2 * acos(min(1, max(-1, w)))),
            (x: CGFloat(x / s), y: CGFloat(y / s), z: CGFloat(z / s))
        )
    }
}

/// 图标的转动状态，外加一个很小的物理模型：
/// 转得快时只受摩擦力，自由滑行；慢下来后像被磁铁吸住一样回到最近的正面，并带一点回弹。
@Observable
private final class IconMotion {
    /// 绕 Y 轴的角度（度），0 / 360 / 720… 都是正面
    private(set) var yaw: Double = 0
    /// 绕 X 轴的角度（度），只在上下拖动时轻微倾斜
    private(set) var pitch: Double = 0
    /// 正在惯性滑行或回弹，需要逐帧推进
    private(set) var isCoasting = false
    /// 每次停稳加一，用来触发触感反馈
    private(set) var landings = 0

    @ObservationIgnored var hasPlayedIntro = false
    @ObservationIgnored private var yawVelocity: Double = 0     // 度/秒
    @ObservationIgnored private var pitchVelocity: Double = 0   // 度/秒
    @ObservationIgnored private var lastTick: Date?
    @ObservationIgnored private var grab: Grab?

    private struct Grab {
        let yaw: Double
        let pitch: Double
        let translation: CGSize
    }

    /// 手感参数，想调就调这里
    private enum Tuning {
        static let degreesPerPoint = 0.75     // 手指每移动 1pt 转多少度
        static let pitchPerPoint = 0.3
        static let maxPitch = 24.0            // 上下最多倾斜多少度（橡皮筋）
        static let maxSpeed = 2_600.0         // 甩出去的最大角速度
        static let maxPitchSpeed = 500.0
        static let captureSpeed = 420.0       // 低于这个速度开始被吸回正面
        static let stiffness = 70.0           // 吸回正面的力度
        static let damping = 11.0             // 回到正面时的阻尼，越小回弹越明显
        static let friction = 1.3             // 自由滑行时的摩擦，越小转得越久
        static let pitchStiffness = 150.0
        static let pitchDamping = 18.0
        static let substep = 1.0 / 240
    }

    // MARK: 输入

    func dragChanged(_ translation: CGSize) {
        if grab == nil {
            // 从当前角度开始跟手，正在转的也会被一把按停
            grab = Grab(yaw: yaw, pitch: pitch, translation: translation)
            isCoasting = false
            yawVelocity = 0
            pitchVelocity = 0
        }
        guard let grab else { return }
        let dx = Double(translation.width - grab.translation.width)
        let dy = Double(translation.height - grab.translation.height)
        yaw = grab.yaw + dx * Tuning.degreesPerPoint
        pitch = Self.rubberBand(grab.pitch - dy * Tuning.pitchPerPoint, limit: Tuning.maxPitch)
    }

    func dragEnded(velocity: CGSize) {
        grab = nil
        yawVelocity = Self.clamp(Double(velocity.width) * Tuning.degreesPerPoint, to: Tuning.maxSpeed)
        pitchVelocity = Self.clamp(-Double(velocity.height) * Tuning.pitchPerPoint, to: Tuning.maxPitchSpeed)
        resume()
    }

    /// 手势被系统取消（比如列表开始滚动）时不会走 onEnded，这里兜底让它回弹
    func endDragIfNeeded() {
        guard grab != nil else { return }
        grab = nil
        resume()
    }

    func spin(by speed: Double) {
        guard grab == nil else { return }
        yawVelocity += speed
        resume()
    }

    private func resume() {
        lastTick = nil
        isCoasting = true
    }

    // MARK: 逐帧推进

    func step(to now: Date) {
        guard isCoasting else { return }
        guard let last = lastTick else {
            lastTick = now
            return
        }
        lastTick = now

        // 切到后台再回来时 dt 会很大，截断一下避免一下子跳太远
        var remaining = min(now.timeIntervalSince(last), 1.0 / 15)
        var y = yaw, p = pitch
        var vy = yawVelocity, vp = pitchVelocity

        while remaining > 0 {
            let dt = min(remaining, Tuning.substep)
            remaining -= dt

            let offset = y.remainder(dividingBy: 360)   // 离最近的正面差多少度，-180...180
            // 恰好停在背面正中（不稳定平衡点）时轻推一下，免得卡住
            if abs(offset) > 175, abs(vy) < 15 {
                vy += offset > 0 ? -40 : 40
            }

            // grip：0 = 自由滑行，1 = 完全被吸住
            let ratio = vy / Tuning.captureSpeed
            let grip = exp(-ratio * ratio)
            let pull = Tuning.stiffness * grip * sin(offset * .pi / 180) * 180 / .pi
            let resistance = (Tuning.friction + (Tuning.damping - Tuning.friction) * grip) * vy
            vy -= (pull + resistance) * dt
            y += vy * dt

            vp -= (Tuning.pitchStiffness * p + Tuning.pitchDamping * vp) * dt
            p += vp * dt
        }

        let settled = abs(y.remainder(dividingBy: 360)) < 0.1 && abs(vy) < 2
            && abs(p) < 0.1 && abs(vp) < 2

        if settled {
            yaw = 0
            pitch = 0
            yawVelocity = 0
            pitchVelocity = 0
            lastTick = nil
            isCoasting = false
            landings += 1
        } else {
            yaw = y
            pitch = p
            yawVelocity = vy
            pitchVelocity = vp
        }
    }

    private static func clamp(_ value: Double, to limit: Double) -> Double {
        min(max(value, -limit), limit)
    }

    /// 超出范围以后越拖越费劲
    private static func rubberBand(_ value: Double, limit: Double) -> Double {
        limit * tanh(value / limit)
    }
}

#Preview {
    NavigationStack {
        AboutView()
    }
}
