import SwiftUI
import WUSTFoundation

// 教务工具共享的基础设施：文本 / 学分 / 日期工具、语义色调、筛选条、卡片、圆环、进度条、详情页。
// 拆分前它们都是 AcademicTools.swift 里的 private 声明，拆分后改为模块内可见。

// MARK: - 文本与数值

/// 去掉首尾空白，空串视为 nil；String 与 String? 都能直接传入
func academicText(_ value: String?) -> String? {
    guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
    return trimmed
}

/// 把可能是非可选的值统一提升为可选，便于 if-let
func academicOptional<Value>(_ value: Value?) -> Value? { value }

/// WUSTFoundation 里部分整数字段（如日期的月、日）的具体类型不确定，统一转成 Int
func academicInt<Value>(_ value: Value) -> Int? {
    if let number = value as? Int { return number }
    return Int(String(describing: value))
}

func credit(_ value: Decimal?) -> String { value?.formatted() ?? "—" }

/// “2023-2024-1” → “2023–24 第一学期”；认不出的格式原样返回
func academicTermName(_ id: String?) -> String? {
    guard let id = academicText(id) else { return nil }
    let parts = id.split(separator: "-").map { String($0) }
    guard parts.count == 3,
          parts[0].count == 4, Int(parts[0]) != nil,
          parts[1].count == 4, Int(parts[1]) != nil,
          let index = Int(parts[2]), (1...3).contains(index)
    else { return id }
    let term = [String(localized: "第一学期"), String(localized: "第二学期"), String(localized: "第三学期")][index - 1]
    return "\(parts[0])–\(parts[1].suffix(2)) \(term)"
}

enum AcademicCredit {
    /// 已获 / 要求，限制在 0...1；要求学分缺失或为 0 时返回 nil
    static func ratio(_ earned: Decimal?, _ required: Decimal?) -> Double? {
        guard let earned, let required, required > 0 else { return nil }
        let ratio = NSDecimalNumber(decimal: earned / required).doubleValue
        return min(max(ratio, 0), 1)
    }

    static func completed(_ earned: Decimal?, _ required: Decimal?) -> Bool {
        guard let earned, let required, required > 0 else { return false }
        return earned >= required
    }

    /// 距离要求还差多少学分；已达标或数据缺失时返回 nil
    static func remaining(_ earned: Decimal?, _ required: Decimal?) -> Decimal? {
        guard let earned, let required, required > earned else { return nil }
        return required - earned
    }
}

enum AcademicCalendar {
    static let timeZone = TimeZone(identifier: "Asia/Shanghai")!

    /// 北京时间、周一为一周第一天的公历
    static let shanghai: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = AcademicCalendar.timeZone
        calendar.locale = Locale(identifier: "zh_CN")
        calendar.firstWeekday = 2
        return calendar
    }()

    /// Calendar 的 weekday（1 = 周日）→ “一” … “日”
    static func weekdayName(_ weekday: Int?) -> String {
        guard let weekday, (1...7).contains(weekday) else { return "" }
        return ["日", "一", "二", "三", "四", "五", "六"][weekday - 1]
    }
}

// MARK: - 语义色调

enum AcademicTone: Hashable {
    case standard, muted, accent, positive, warning, negative

    var color: Color {
        switch self {
        case .standard: return .primary
        case .muted: return .secondary
        case .accent: return .accentColor
        case .positive: return .green
        case .warning: return .orange
        case .negative: return .red
        }
    }

    /// 只给“不及格”和“优秀”上色，其余保持正文色，避免满屏彩色
    init(score: String) {
        if let value = Double(score) {
            self = value < 60 ? .negative : (value >= 90 ? .positive : .standard)
        } else if Self.mentions(score, ["不及格", "不合格", "缺考", "作弊", "取消"]) {
            self = .negative
        } else if score.contains("优") {
            self = .positive
        } else {
            self = .standard
        }
    }

    init(status text: String) {
        if Self.mentions(text, ["不及格", "不合格", "未通过", "未达标", "未完成"]) {
            self = .negative
        } else if Self.mentions(text, ["在修", "修读中", "进行中", "审核中"]) {
            self = .accent
        } else if Self.mentions(text, ["已", "通过", "合格", "优秀", "良好", "完成"]) {
            self = .positive
        } else {
            self = .muted
        }
    }

    private static func mentions(_ text: String, _ keywords: [String]) -> Bool {
        keywords.contains { text.contains($0) }
    }
}

// MARK: - 页面与卡片

extension View {
    /// 教务页面统一的底色
    func academicPage() -> some View {
        background(AppPaletteBackground())
    }

    /// 内容卡片。glow 会在卡片顶部铺一层很淡的语义色，只给详情页的主卡片用
    func academicCard(padding: CGFloat = 16, radius: CGFloat = 18, glow: Color? = nil) -> some View {
        modifier(AcademicCardModifier(padding: padding, radius: radius, glow: glow))
    }
}

private struct AcademicCardModifier: ViewModifier {
    let padding: CGFloat
    let radius: CGFloat
    let glow: Color?

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color.fiveEggsSecondarySystemGroupedBackground)
                    .overlay {
                        if let glow {
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .fill(RadialGradient(
                                    colors: [glow.opacity(0.18), glow.opacity(0)],
                                    center: .top, startRadius: 0, endRadius: 240
                                ))
                        }
                    }
            }
    }
}

/// 卡片里的行、票根等可点元素：按下时轻微收缩，替代 List 的高亮
struct AcademicPressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Color.primary)
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

struct AcademicHairline: View {
    var body: some View {
        Rectangle()
            .fill(Color.fiveEggsSeparator)
            .frame(height: 0.5)
            .accessibilityHidden(true)
    }
}

struct AcademicSectionHeader: View {
    let title: String
    var detail: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(LocalizedStringKey(title))
                .font(.title3.weight(.bold))
            Spacer(minLength: 8)
            if let detail {
                Text(detail)
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

struct AcademicEmptyState: View {
    let title: String
    var message: String? = nil
    let systemImage: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 32, weight: .medium))
                .foregroundStyle(.tint)
                .frame(width: 72, height: 72)
                .background(Circle().fill(Color.accentColor.opacity(0.1)))
            Text(LocalizedStringKey(title))
                .font(.headline)
                .multilineTextAlignment(.center)
            if let message {
                Text(LocalizedStringKey(message))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 56)
        .padding(.horizontal, 24)
        .accessibilityElement(children: .combine)
    }
}

/// 两列等高网格：同一行的两张卡片自动拉成一样高
struct AcademicTwoColumnGrid<Item, Cell: View>: View {
    private let items: [Item]
    private let spacing: CGFloat
    private let cell: (Item) -> Cell

    init(_ items: [Item], spacing: CGFloat = 12, @ViewBuilder cell: @escaping (Item) -> Cell) {
        self.items = items
        self.spacing = spacing
        self.cell = cell
    }

    var body: some View {
        Grid(horizontalSpacing: spacing, verticalSpacing: spacing) {
            ForEach(Array(stride(from: 0, to: items.count, by: 2)), id: \.self) { start in
                GridRow {
                    cell(items[start])
                    if start + 1 < items.count {
                        cell(items[start + 1])
                    } else {
                        Color.clear.frame(height: 0)
                    }
                }
            }
        }
    }
}

// MARK: - 筛选条

/// 固定在导航栏下方、可横向滚动的筛选条
struct AcademicFilterBar<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) { content }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
        }
        .background(.bar, ignoresSafeAreaEdges: [])
        .overlay(alignment: .bottom) { AcademicHairline() }
    }
}

struct AcademicChipLabel: View {
    let text: String
    var systemImage: String? = nil
    var isActive = false
    var showsChevron = false

    var body: some View {
        HStack(spacing: 5) {
            if let systemImage {
                Image(systemName: systemImage).font(.caption.weight(.bold))
            }
            Text(LocalizedStringKey(text)).lineLimit(1)
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .opacity(0.7)
            }
        }
        .font(.subheadline.weight(isActive ? .semibold : .medium))
        .foregroundStyle(isActive ? Color.white : Color.primary)
        .padding(.horizontal, 13)
        .padding(.vertical, 7)
        .background {
            if isActive {
                Capsule().fill(Color.accentColor)
            } else {
                Capsule()
                    .fill(Color.fiveEggsSecondarySystemGroupedBackground)
                    .overlay { Capsule().strokeBorder(Color.fiveEggsSeparator, lineWidth: 0.5) }
            }
        }
        .contentShape(Capsule())
    }
}

struct AcademicFilterMenu<Option>: View {
    let title: String
    /// 非 nil 时提供“全部”选项（tag 为空串）
    let allTitle: String?
    let options: [Option]
    let id: KeyPath<Option, String>
    let name: KeyPath<Option, String>
    @Binding var selection: String

    var body: some View {
        Menu {
            Picker(LocalizedStringKey(title), selection: $selection) {
                if let allTitle {
                    Text(LocalizedStringKey(allTitle)).tag("")
                }
                ForEach(options.indices, id: \.self) { index in
                    Text(LocalizedStringKey(options[index][keyPath: name])).tag(options[index][keyPath: id])
                }
            }
        } label: {
            AcademicChipLabel(
                text: selectedName ?? allTitle ?? title,
                isActive: allTitle != nil && !selection.isEmpty,
                showsChevron: true
            )
        }
        .accessibilityLabel(Text(LocalizedStringKey(title)))
    }

    private var selectedName: String? {
        options.first { $0[keyPath: id] == selection }.map { $0[keyPath: name] }
    }
}

struct AcademicToggleChip: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            AcademicChipLabel(text: title, systemImage: isOn ? "checkmark" : nil, isActive: isOn)
                .animation(.easeOut(duration: 0.15), value: isOn)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

// MARK: - 小部件

struct AcademicTag: View {
    let text: String
    let color: Color

    init(_ text: String, tone: AcademicTone = .muted) {
        self.text = text
        self.color = tone.color
    }

    init(_ text: String, color: Color) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(color)
            .background(color.opacity(0.13), in: Capsule())
    }
}

/// 图标 + 主信息 + 可选的次要信息（颜色更浅），用于时间、地点
struct AcademicMeta: View {
    let text: String
    let detail: String?
    let systemImage: String

    init(_ text: String, detail: String? = nil, systemImage: String) {
        self.text = text
        self.detail = detail
        self.systemImage = systemImage
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.caption)
                .frame(width: 16)
            Text(text)
            if let detail {
                Text(detail).foregroundStyle(.tertiary)
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}

/// 一行小字的附属信息，用间距分隔而不是拼接成长串
struct AcademicMetaRow: View {
    let items: [String]

    var body: some View {
        if !items.isEmpty {
            HStack(spacing: 10) {
                ForEach(items.indices, id: \.self) { Text(items[$0]) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
    }
}

// MARK: - 圆环与进度条

/// 渐变圆环。animated 只在每屏“唯一的那个主角”上打开，列表里的小圆环保持静止
struct AcademicRing<Center: View>: View {
    private let progress: Double
    private let lineWidth: CGFloat
    private let tint: Color
    private let animated: Bool
    private let center: Center

    @State private var revealed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        progress: Double,
        lineWidth: CGFloat = 6,
        tint: Color = .accentColor,
        animated: Bool = false,
        @ViewBuilder center: () -> Center
    ) {
        self.progress = min(max(progress, 0), 1)
        self.lineWidth = lineWidth
        self.tint = tint
        self.animated = animated
        self.center = center()
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(tint.opacity(0.14), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: CGFloat(animated && !revealed ? 0 : progress))
                .stroke(
                    AngularGradient(
                        colors: [tint.opacity(0.55), tint],
                        center: .center,
                        startAngle: .degrees(0),
                        endAngle: .degrees(360 * max(progress, 0.001))
                    ),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
            center
        }
        .padding(lineWidth / 2)
        .onAppear {
            guard animated, !revealed else { return }
            if reduceMotion {
                revealed = true
            } else {
                withAnimation(.spring(response: 0.9, dampingFraction: 0.85).delay(0.1)) { revealed = true }
            }
        }
    }
}

extension AcademicRing where Center == EmptyView {
    init(progress: Double, lineWidth: CGFloat = 6, tint: Color = .accentColor, animated: Bool = false) {
        self.init(progress: progress, lineWidth: lineWidth, tint: tint, animated: animated) { EmptyView() }
    }
}

struct AcademicProgressBar: View {
    let ratio: Double
    var tint: Color = .accentColor
    var height: CGFloat = 8

    var body: some View {
        let value = CGFloat(min(max(ratio, 0), 1))
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(tint.opacity(0.14))
                Capsule()
                    .fill(LinearGradient(colors: [tint.opacity(0.7), tint], startPoint: .leading, endPoint: .trailing))
                    .frame(width: value > 0 ? max(height, proxy.size.width * value) : 0)
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// 标题 + 已获 / 要求 + 进度条；达标后变绿并带勾
struct AcademicProgressRow: View {
    let title: String
    let earned: Decimal?
    let required: Decimal?
    var compact = false

    var body: some View {
        let ratio = AcademicCredit.ratio(earned, required)
        let done = AcademicCredit.completed(earned, required)
        VStack(alignment: .leading, spacing: compact ? 6 : 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title)
                    .font(compact ? Font.subheadline : Font.body.weight(.medium))
                    .foregroundStyle(compact ? Color.secondary : Color.primary)
                if done {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
                Spacer(minLength: 8)
                Text(credit(earned))
                    .font(.system(compact ? .subheadline : .body, design: .rounded).weight(.semibold))
                    .monospacedDigit()
                Text("/ \(credit(required))")
                    .font(compact ? .caption : .subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if let ratio {
                AcademicProgressBar(ratio: ratio, tint: done ? .green : .accentColor, height: compact ? 6 : 8)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 详情页

/// 成绩、考试共用的详情页：顶部主卡片 + 全部字段（短字段两列排，长字段独占一行）
struct AcademicDetailPage<Header: View>: View {
    let title: String
    let fields: [(name: String, value: String)]
    private let header: Header

    init(title: String, fields: [(name: String, value: String)], @ViewBuilder header: () -> Header) {
        self.title = title
        self.fields = fields
        self.header = header()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if !fields.isEmpty {
                    AcademicSectionHeader(title: "详细信息", detail: String(localized: "\(fields.count) 项"))
                    AcademicFieldSheet(fields: fields)
                }
            }
            .padding(16)
        }
        .academicPage()
        .navigationTitle(title)
        .fiveEggsInlineTitle()
    }
}

private struct AcademicField {
    let name: String
    let value: String
}

private struct AcademicFieldSheet: View {
    let fields: [(name: String, value: String)]

    var body: some View {
        let entries = fields.map {
            AcademicField(
                name: $0.name.trimmingCharacters(in: .whitespacesAndNewlines),
                value: academicText($0.value) ?? "—"
            )
        }
        let short = entries.filter { $0.value.count <= 12 }
        let long = entries.filter { $0.value.count > 12 }
        VStack(spacing: 12) {
            if !short.isEmpty {
                AcademicTwoColumnGrid(short) { field in
                    AcademicFieldTile(field: field)
                }
            }
            ForEach(long.indices, id: \.self) { index in
                AcademicFieldTile(field: long[index])
            }
        }
    }
}

private struct AcademicFieldTile: View {
    let field: AcademicField

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(LocalizedStringKey(field.name))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(field.value)
                .font(.body.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(12)
        .background(Color.fiveEggsSecondarySystemGroupedBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
