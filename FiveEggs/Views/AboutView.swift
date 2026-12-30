//
//  AboutView.swift
//  FiveEggs
//
//  Created by 曹恩铭 on 2026/11/29.
//

import SwiftUI
import StoreKit

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - 关于

struct AboutView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var versionNotice: VersionNotice?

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
        .overlay(alignment: .bottom) {
            if let notice = versionNotice {
                VersionNoticeView(message: notice.message)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 24)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                    .task(id: notice) {
                        AccessibilityNotification.Announcement(notice.message).post()
                        do { try await Task.sleep(for: .seconds(2.5)) } catch { return }
                        if versionNotice == notice { versionNotice = nil }
                    }
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: versionNotice)
        #if os(iOS)
        .sensoryFeedback(.impact(weight: .medium), trigger: versionNotice) { _, notice in
            notice != nil
        }
        #endif
        .onDisappear { versionNotice = nil }
        .navigationTitle("关于五颗蛋")
        .onAppear { AppDebug.log("screen.open 关于五颗蛋") }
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

                VersionCapsule(version: version, versionNotice: $versionNotice)
                    .padding(.top, 7)
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, 8)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }
}

private struct VersionNotice: Equatable {
    let id = UUID()
    let message: String
}

private struct VersionNoticeView: View {
    let message: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let label = Label(message, systemImage: "checkmark.circle.fill")
            .labelStyle(.titleAndIcon)
            .font(.subheadline.weight(.medium))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        #if os(visionOS)
        label.glassBackgroundEffect(in: shape)
        #else
        if #available(iOS 26, macOS 26, *) {
            label.glassEffect(.regular, in: shape)
        } else {
            label.background(.thinMaterial, in: shape)
                .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
        }
        #endif
    }
}

private struct VersionCapsule: View {
    struct Release: Decodable {
        let bundleId: String
        let version: String
        let releaseNotes: String?
        let trackId: Int

        func newer(than local: String) -> Bool {
            func parts(_ value: String) -> [Int]? {
                let fields = value.split(separator: ".", omittingEmptySubsequences: false)
                let numbers = fields.compactMap { Int($0) }
                guard (1...3).contains(fields.count), numbers.count == fields.count,
                      numbers.allSatisfy({ $0 >= 0 }) else { return nil }
                return numbers + Array(repeating: 0, count: 3 - numbers.count)
            }
            guard let lhs = parts(local), let rhs = parts(version) else { return false }
            return lhs.lexicographicallyPrecedes(rhs)
        }
    }

    private struct Lookup: Decodable { let results: [Release] }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @State private var update: Release?
    @State private var request = 0
    @State private var manual = false
    @State private var checking = true
    @State private var showResult = false
    @State private var message = ""
    let version: String
    @Binding var versionNotice: VersionNotice?

    var body: some View {
        versionControl
            .buttonStyle(.plain)
            .accessibilityHint(update == nil ? "检查更新" : "有新版本，查看更新详情")
            .task(id: request) { await check() }
            .task {
                for await _ in Storefront.updates {
                    guard !Task.isCancelled else { return }
                    update = nil
                    showResult = false
                    request += 1
                }
            }
            .alert(update.map { "发现新版本 \($0.version)" } ?? "检查更新", isPresented: $showResult) {
                if let update, let url = URL(string: "https://apps.apple.com/app/id\(update.trackId)") {
                    Button("前往 App Store") { openURL(url) }
                }
                Button("关闭", role: .cancel) {}
            } message: {
                Text(message)
            }
    }

    @ViewBuilder private var versionControl: some View {
        #if os(iOS)
        versionLabel
            .gesture(
                LongPressGesture(minimumDuration: 0.5)
                    .exclusively(before: TapGesture())
                    .onEnded { gesture in
                        switch gesture {
                        case .first: copyVersion()
                        case .second: checkManually()
                        }
                    }
            )
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { checkManually() }
            .accessibilityAction(named: Text("复制版本号")) { copyVersion() }
        #else
        Button(action: checkManually) { versionLabel }
            .contextMenu {
                Button("复制版本号", systemImage: "doc.on.doc", action: copyVersion)
            }
        #endif
    }

    private func checkManually() {
        versionNotice = nil
        manual = true
        if !checking { request += 1 }
    }

    private var versionLabel: some View {
        Text("版本 \(version)")
            .font(.footnote.monospacedDigit())
            .foregroundStyle(update == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(scheme == .dark ? Color(red: 0.64, green: 0.83, blue: 1) : Color(red: 0, green: 0.18, blue: 0.4)))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background {
                if update == nil {
                    Capsule().fill(.fill.tertiary)
                } else if reduceMotion {
                    Capsule().fill(Color.blue.opacity(0.31))
                } else {
                    Capsule().fill(Color.blue)
                        .phaseAnimator([false, true]) { view, bright in
                            view.opacity(bright ? 0.44 : 0.18)
                        } animation: { _ in .easeInOut(duration: 1.6) }
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }

    private func copyVersion() {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(version, forType: .string) else { return }
        #else
        UIPasteboard.general.string = version
        #endif
        versionNotice = VersionNotice(message: String(localized: "已复制版本号"))
    }

    private func check() async {
        checking = true
        update = nil
        defer { if !Task.isCancelled { checking = false } }
        do {
            // StoreKit supplies alpha-3. Normalize it to the lookup API’s alpha-2 region.
            guard let storefront = await Storefront.current,
                  let country = Locale(identifier: "en_\(storefront.countryCode)").region?.identifier.lowercased(),
                  country.count == 2 else { throw URLError(.resourceUnavailable) }
            try Task.checkCancellation()
            guard let id = Bundle.main.bundleIdentifier,
                  let local = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                  let url = URL(string: "https://itunes.apple.com/lookup?country=\(country)&bundleId=\(id)")
            else { throw URLError(.badURL) }
            let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 10))
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let release = try JSONDecoder().decode(Lookup.self, from: data).results.first(where: { $0.bundleId == id })
            else { throw URLError(.badServerResponse) }
            try Task.checkCancellation()
            update = release.newer(than: local) ? release : nil
            if update == nil {
                if manual { versionNotice = VersionNotice(message: String(localized: "当前已是最新版本")) }
                manual = false
                return
            }
            message = release.releaseNotes ?? String(localized: "可前往 App Store 查看更新。")
        } catch {
            guard !Task.isCancelled else { return }
            message = "暂时无法获取 App Store 版本信息，请稍后重试。"
        }
        showResult = manual
        manual = false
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
        .desktopToolWidth()
        .navigationTitle("开源许可")
        .onAppear { AppDebug.log("screen.open 开源许可") }
        .fiveEggsInlineTitle()
    }
}

// MARK: - 列表行组件

/// 系统设置风格的彩色圆角小图标
struct SettingsIcon: View {
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric private var side: CGFloat

    private let symbol: String
    private let tint: Color

    init(_ symbol: String, tint: Color, size: CGFloat = 29) {
        _side = ScaledMetric(wrappedValue: size, relativeTo: .body)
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

    #if DEBUG
    @State private var effect = IconSpinEffect.peek
    @State private var pickingEffect = false
    @State private var replay = 0
    #else
    private let effect = IconSpinEffect.peek
    #endif
    private static let tapSpeed = 900.0   // 度/秒

    var body: some View {
        TimelineView(.animation(paused: reduceMotion || !motion.isAnimating)) { timeline in
            AppIcon3D(size: size, yaw: motion.yaw, pitch: motion.pitch,
                      effect: effect, burst: reduceMotion ? nil : motion.burst)
                .onChange(of: timeline.date) { _, now in
                    motion.step(to: now, effect: effect)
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
        #if DEBUG
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.5, maximumDistance: 5)
            .onEnded { _ in pickingEffect = true })
        .confirmationDialog("试试旋转特效", isPresented: $pickingEffect, titleVisibility: .visible) {
            ForEach(IconSpinEffect.allCases, id: \.self) { candidate in
                Button(candidate.rawValue) {
                    effect = candidate
                    replay += 1
                }
            }
        }
        .task(id: replay) {
            guard replay > 0 else { return }
            // 等待菜单收起，避免遮住演示的前半段。
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled, !reduceMotion, !isDragging else { return }
            motion.previewEffect()
        }
        #endif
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

    /// 第一次出现时轻轻偏转再回正，提示它是能转的；开启“减弱动态效果”时不转
    private func playIntro() async {
        guard !motion.hasPlayedIntro else { return }
        motion.hasPlayedIntro = true
        guard !reduceMotion else { return }
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled else { return }
        guard !motion.isCoasting else { return }
        motion.spin(by: 443)  // 按当前阻尼，峰值约 35°
    }
}

/// 圆角切片连接正反面，垂直的侧板填补接近 90° 时切片之间的空隙。
private struct AppIcon3D: View {
    @Environment(\.colorScheme) private var scheme
    let size: CGFloat
    let yaw: Double     // 度
    let pitch: Double   // 度

    let effect: IconSpinEffect
    let burst: IconSpinBurst?

    private static let perspective: CGFloat = 0.4

    private var thickness: CGFloat { size * 0.075 }
    private var layerCount: Int { Int((thickness / 0.75).rounded()) + 1 }
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: size * 0.2237, style: .continuous)
    }

    var body: some View {
        ZStack {
            groundShadow(spread: abs(cos(yaw * .pi / 180)))
            rotatingIcon.modifier(IconSpinPresentation(effect: effect, burst: burst, size: size))
        }
        .frame(width: size, height: size)
    }

    private var rotatingIcon: some View {
        let yawRadians = yaw * .pi / 180
        let pitchRadians = pitch * .pi / 180
        let facing = cos(yawRadians) * cos(pitchRadians)   // > 0：正面朝着屏幕外
        let glare = sin(yawRadians)
        let rotation = Self.orientation(yaw: yawRadians, pitch: pitchRadians)

        return ZStack {
            if abs(glare) > 0.8 {
                let side = Self.orientation(
                    yaw: yawRadians - (glare > 0 ? .pi / 2 : -.pi / 2),
                    pitch: pitchRadians
                )
                RoundedRectangle(cornerRadius: thickness * 0.35)
                    .fill(edgeMaterial)
                    .frame(width: thickness, height: size * 0.99)
                    .frame(width: size, height: size)
                    .rotation3DEffect(side.angle, axis: side.axis, anchorZ: -size * 0.32,
                                      perspective: Self.perspective)
            }

            ForEach(0..<layerCount, id: \.self) { index in
                let depth = thickness * (CGFloat(index) / CGFloat(layerCount - 1) - 0.5)
                shape.fill(edgeMaterial)
                    .rotation3DEffect(rotation.angle, axis: rotation.axis, anchorZ: -depth,
                                      perspective: Self.perspective)
            }

            let back = facing < 0
            face(mirrored: back, facing: facing, glare: back ? -glare : glare)
                .rotation3DEffect(rotation.angle, axis: rotation.axis,
                                  anchorZ: (back ? 1 : -1) * thickness / 2,
                                  perspective: Self.perspective)
                .opacity(min(1, max(0, (abs(facing) - 0.025) / 0.06)))
        }
        .frame(width: size, height: size)
    }

    private var edgeMaterial: LinearGradient {
        let base = scheme == .dark ? Color(white: 0.19) : Color(red: 0.13, green: 0.4, blue: 0.68)
        return LinearGradient(colors: [scheme == .dark ? Color(white: 0.42) : .cyan, base, base,
                                       scheme == .dark ? Color(white: 0.12) : .blue],
                              startPoint: .top, endPoint: .bottom)
    }

    private func face(mirrored: Bool, facing: Double, glare: Double) -> some View {
        artworkView
            .scaleEffect(x: mirrored ? -1 : 1, y: 1)
            .overlay { Color.black.opacity((1 - abs(facing)) * 0.35) }   // 越侧过去越暗
            .overlay { glareView(glare) }
            .clipShape(shape)
            .overlay {
                if scheme == .dark {
                    let rim = LinearGradient(
                        colors: [.white.opacity(0.32), .white.opacity(0.04),
                                 .white.opacity(0.03), .white.opacity(0.22)],
                        startPoint: .top, endPoint: .bottom
                    )
                    shape.strokeBorder(rim, lineWidth: size * 0.007)
                    shape.strokeBorder(rim, lineWidth: size * 0.014)
                        .blur(radius: size * 0.012)
                        .opacity(0.45)
                        .clipShape(shape)
                } else {
                    shape.strokeBorder(.white.opacity(0.2), lineWidth: 0.5)
                }
            }
    }

    private var artworkView: some View {
        Image(scheme == .dark ? "AppIconDisplayDark" : "AppIconDisplay")
            .resizable()
            .interpolation(.high)
            .scaledToFill()
            .frame(width: size, height: size)
            .background {
                if scheme == .dark {
                    LinearGradient(
                        colors: [Color(white: 0.135), Color(white: 0.09), Color(white: 0.05)],
                        startPoint: .top, endPoint: .bottom
                    )
                }
            }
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
        .opacity(min(1, abs(tilt) * (scheme == .dark ? 0.55 : 1.4)))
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
final class IconMotion {
    /// 绕 Y 轴的角度（度），0 / 360 / 720… 都是正面
    private(set) var yaw: Double = 0
    /// 绕 X 轴的角度（度），只在上下拖动时轻微倾斜
    private(set) var pitch: Double = 0
    /// 正在惯性滑行或回弹，需要逐帧推进
    private(set) var isCoasting = false
    /// 每次停稳加一，用来触发触感反馈
    private(set) var landings = 0

    @ObservationIgnored var hasPlayedIntro = false
    private(set) var burst: IconSpinBurst?
    var isAnimating: Bool { isCoasting || burst != nil }
    @ObservationIgnored private var spinSpeed: Double = 0     // 度/秒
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
            burst = nil
            spinSpeed = 0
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
        spinSpeed = Self.clamp(Double(velocity.width) * Tuning.degreesPerPoint, to: Tuning.maxSpeed)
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
        spinSpeed += speed
        resume()
    }

    #if DEBUG
    func previewEffect() {
        guard grab == nil else { return }
        spinSpeed = 2_200
        burst = nil
        resume()
    }
    #endif

    private func resume() {
        if burst == nil { burst = IconSpinBurst(speed: spinSpeed) }
        lastTick = nil
        isCoasting = true
    }

    // MARK: 逐帧推进

    func step(to now: Date, effect: IconSpinEffect) {
        guard isAnimating else { return }
        guard let last = lastTick else {
            lastTick = now
            return
        }
        lastTick = now

        // 切到后台再回来时 dt 会很大，截断一下避免一下子跳太远
        var remaining = min(max(0, now.timeIntervalSince(last)), 1.0 / 15)
        if var active = burst {
            active.progress += remaining / effect.duration
            burst = active.progress >= 1 ? nil : active
        }
        // 图标先停稳时，特效仍能自然收回，落地触感只触发一次。
        guard isCoasting else { return }
        var y = yaw, p = pitch
        var vy = spinSpeed, vp = pitchVelocity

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
            spinSpeed = 0
            pitchVelocity = 0
            isCoasting = false
            landings += 1
        } else {
            yaw = y
            pitch = p
            spinSpeed = vy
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
