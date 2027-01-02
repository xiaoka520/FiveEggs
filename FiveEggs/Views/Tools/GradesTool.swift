import SwiftUI
import WUSTFoundation

// MARK: - 课程成绩
//
// 顶部是本次筛选结果的概览：平均学分绩点 + 绩点段分布；下面按学期分组。
// 每门课前面是一枚按绩点填充的表盘，点进去是放大的表盘和全部字段。

struct GradesTool: View {
    let campus: CampusSession?
    @State private var term = ""
    @State private var nature = ""
    @State private var bestOnly = false
    @State private var includesRetakes = false
    @State private var courseName = ""
    @State private var submittedName = ""

    var body: some View {
        VStack(spacing: 0) {
            AcademicFilterBar {
                CachedToolQuery(key: "grades.options.v2", query: true, load: { _ in try await campus?.readGradeOptions() ?? ReviewSamples.gradeOptions }) { options in
                    HStack(spacing: 8) {
                        AcademicFilterMenu(
                            title: "学期", systemImage: "calendar", allTitle: "全部学期",
                            options: options.terms.filter { !$0.id.isEmpty },
                            id: \.id, name: \.name, selection: $term
                        )
                        AcademicFilterMenu(
                            title: "课程性质", systemImage: "line.3.horizontal.decrease", allTitle: "全部性质",
                            options: options.courseNatures.filter { !$0.id.isEmpty },
                            id: \.id, name: \.name, selection: $nature
                        )
                    }
                    .onChange(of: options.terms, initial: true) {
                        if !term.isEmpty && !options.terms.contains(where: { $0.id == term }) {
                            term = ""
                        }
                    }
                    .onChange(of: options.courseNatures, initial: true) {
                        if !nature.isEmpty && !options.courseNatures.contains(where: { $0.id == nature }) {
                            nature = ""
                        }
                    }
                }
                AcademicToggleChip(title: "只看最好成绩", isOn: $bestOnly)
                AcademicToggleChip(title: "包含补重", isOn: $includesRetakes)
            }
            .desktopToolWidth(1040)
            ScrollView {
                CachedToolQuery(metricKey: "grades.results", query: GradeQuery(
                    termID: term.isEmpty ? nil : term, courseNatureID: nature.isEmpty ? nil : nature,
                    courseName: submittedName, displayMode: bestOnly ? .best : .all, includesRetakes: includesRetakes
                ), load: { query in try await campus?.readGrades(query) ?? ReviewSamples.grades(query) }) { report in
                    GradeResults(report: report, isDemo: campus == nil).equatable()
                }
                .padding(16)
                .desktopToolWidth(1040)
            }
        }
        .academicPage()
        .searchable(text: $courseName, prompt: "搜索课程名称")
        .onSubmit(of: .search) {
            submittedName = courseName.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        .onChange(of: courseName) { _, newValue in
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                submittedName = ""
            }
        }
        .navigationTitle("课程成绩")
        #if !os(macOS)
        .fiveEggsInlineTitle()
        #endif
    }
}

// MARK: - 数据

/// 一条成绩记录的中立描述，屏蔽 WUSTFoundation 的具体类型
struct GradeEntry {
    let course: String
    let score: String
    /// 教务系统给出的课程绩点（原样文本，可能缺失）
    let gradePoint: String?
    let term: String?
    let fields: [(name: String, value: String)]

    /// 归段优先看绩点（教务绩点或换算绩点），没有绩点时才按成绩文本的关键词
    var band: ScoreBand? {
        if let point { return ScoreBand(point: point) }
        return ScoreBand(score: score)
    }
    var tone: AcademicTone { AcademicTone(score: score) }
    var creditText: String? { field("学分") }
    var credits: Double? {
        guard let text = creditText, let value = Double(text), value.isFinite, value > 0 else { return nil }
        return value
    }
    var nature: String? { field("课程性质", "课程属性") }

    /// 课程绩点：优先用教务系统的“绩点”字段，缺失时按武科大学籍管理规定换算
    var point: Double? {
        if let gradePoint, let value = Double(gradePoint), (0...GradePointTable.maxPoint).contains(value) { return value }
        return GradePointTable.point(forScore: score)
    }

    /// 表盘填充比例：按绩点在 4 分制中的位置，无绩点时退回等级代表值
    var dialProgress: Double {
        if let point { return min(max(point / GradePointTable.maxPoint, 0), 1) }
        return band?.representativeProgress ?? 0
    }

    /// 学分、课程性质（字段不存在时自动省略）
    var metaItems: [String] {
        [creditText.map { String(localized: "\($0) 学分") }, nature].compactMap { $0 }
    }

    /// 详情页额外带上学期
    var detailMetaItems: [String] {
        [academicTermName(term)].compactMap { $0 } + metaItems
    }

    private func field(_ names: String...) -> String? {
        fields.first { names.contains($0.name.trimmingCharacters(in: .whitespaces)) }
            .flatMap { academicText($0.value) }
    }
}

/// 绩点段：既决定表盘颜色，也是顶部分布图的分组（4 分制）
enum ScoreBand: Int, CaseIterable, Identifiable {
    case fail, pass, fair, good, excellent

    var id: Int { rawValue }

    init?(score: String) {
        if Self.mentions(score, ["不及格", "不合格", "缺考", "作弊", "取消", "未通过", "不通过"]) {
            self = .fail
        } else if Self.mentions(score, ["优"]) {
            self = .excellent
        } else if Self.mentions(score, ["良"]) {
            self = .good
        } else if score == "中" || Self.mentions(score, ["中等"]) {
            self = .fair
        } else if Self.mentions(score, ["及格", "合格", "通过"]) {
            self = .pass
        } else {
            return nil
        }
    }

    /// 按绩点归段，与校规分数段一一对应：4.0 ↔ 90–100，3.3–3.7 ↔ 82–89，2.7–3.0 ↔ 75–81，1.0–2.3 ↔ 60–74
    init?(point: Double) {
        if point >= 4.0 { self = .excellent }
        else if point >= 3.3 { self = .good }
        else if point >= 2.7 { self = .fair }
        else if point > 0 { self = .pass }
        else { self = .fail }
    }

    private static func mentions(_ text: String, _ keywords: [String]) -> Bool {
        keywords.contains { text.contains($0) }
    }

    /// 绩点段的范围文案（不及格段用“0”，避免出现“0–0.9”这种歧义）
    var range: String { ["0", "1.0–2.3", "2.7–3.0", "3.3–3.7", "4.0"][rawValue] }
    var title: String {
        [String(localized: "不及格"), String(localized: "及格"), String(localized: "中等"),
         String(localized: "良好"), String(localized: "优秀")][rawValue]
    }
    var representativeProgress: Double { [0.4, 0.65, 0.75, 0.85, 0.95][rawValue] }

    var color: Color {
        switch self {
        case .fail: return .red
        case .pass: return .orange
        case .fair: return .yellow
        case .good: return .teal
        case .excellent: return .green
        }
    }
}

struct GradeSummary {
    /// 平均学分绩点：Σ(课程绩点 × 学分) / Σ学分（只算有绩点且有学分的课程）
    let gpa: Double?
    /// 仅统计已明确通过的课程，未出分和缓考不算已获学分
    let earnedCredits: Double?
    let failCount: Int
    let bandCounts: [ScoreBand: Int]

    var headline: Double? { gpa }

    init(_ entries: [GradeEntry]) {
        var weightSum = 0.0
        var pointSum = 0.0
        var creditSum = 0.0
        var hasCredits = false
        var counts: [ScoreBand: Int] = [:]
        for entry in entries {
            guard let band = entry.band else { continue }
            counts[band, default: 0] += 1
            guard let credits = entry.credits else { continue }
            if band != .fail {
                creditSum += credits
                hasCredits = true
            }
            if let point = entry.point {
                weightSum += credits
                pointSum += point * credits
            }
        }
        gpa = weightSum > 0 ? pointSum / weightSum : nil
        earnedCredits = hasCredits ? creditSum : nil
        bandCounts = counts
        failCount = counts[.fail] ?? 0
    }
}

private struct GradeTermGroup: Identifiable {
    let id: String
    let title: String
    let entries: [GradeEntry]

    let average: Double?

    /// 按学期首次出现的顺序分组，保留接口返回的排序
    static func make(from entries: [GradeEntry]) -> [GradeTermGroup] {
        var order: [String] = []
        var buckets: [String: [GradeEntry]] = [:]
        for entry in entries {
            let key = entry.term ?? ""
            if buckets[key] == nil { order.append(key) }
            buckets[key, default: []].append(entry)
        }
        return order.map { key in
            let values = buckets[key] ?? []
            return GradeTermGroup(id: key, title: academicTermName(key) ?? String(localized: "未标注学期"),
                                  entries: values, average: GradeSummary(values).gpa)
        }
    }
}

private func gradeNumber(_ value: Double, digits: Int = 2) -> String {
    value.formatted(.number.precision(.fractionLength(digits)))
}

private func gradePointText(_ point: Double?) -> String {
    point.map { gradeNumber($0) } ?? "—"
}

/// 武科大 4 分制绩点对照表（《武汉科技大学普通本科学生学籍管理规定》武科大教发〔2024〕35 号 第三十一条）
private enum GradePointTable {
    static let maxPoint = 4.0

    /// (分数下限, 绩点)，按分数降序；60 分以下为 0
    private static let steps: [(minScore: Double, point: Double)] = [
        (90, 4.0), (85, 3.7), (82, 3.3), (78, 3.0), (75, 2.7),
        (72, 2.3), (68, 2.0), (64, 1.5), (60, 1.0),
    ]

    /// 等级制（A / A- / B+ …）对应的绩点
    private static let letterGrades: [String: Double] = [
        "A": 4.0, "A-": 3.7, "B+": 3.3, "B": 3.0, "B-": 2.7,
        "C+": 2.3, "C": 2.0, "C-": 1.5, "D": 1.0, "F": 0,
    ]

    /// 按百分制成绩或等级制成绩换算绩点；两者都对不上时为 nil（如“免修”“缓考”等）
    static func point(forScore score: String) -> Double? {
        let text = score.trimmingCharacters(in: .whitespacesAndNewlines)
        if let value = Double(text) {
            guard (0...100).contains(value) else { return nil }
            guard value < 60 else {
                for step in steps where value >= step.minScore { return step.point }
                return maxPoint
            }
            return 0
        }
        return letterGrades[text.uppercased()]
    }
}

// MARK: - 列表

// Keep filtering text, geometry and accessibility changes out of the report
// projection. A changed report (including amended scores) replaces the full board.
struct GradeResults: View, Equatable {
    let report: GradeReport?
    let isDemo: Bool

    var body: some View {
        let entries = report?.records.map { record in
            GradeEntry(course: record.courseName, score: academicText("\(record.score)") ?? "—",
                       gradePoint: record.gradePoint.flatMap(academicText), term: academicText(record.termID),
                       fields: record.fields.map { (name: $0.name, value: $0.value) })
        } ?? []
        GradeBoard(groups: GradeTermGroup.make(from: entries), summary: GradeSummary(entries),
                   count: entries.count, isDemo: isDemo, loading: report == nil)
    }
}

private struct GradeBoard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var twoColumns = false
    let groups: [GradeTermGroup]
    let summary: GradeSummary
    let count: Int
    let isDemo: Bool
    var loading = false

    var body: some View {
        if count == 0 && !loading {
            AcademicEmptyState(
                title: "没有符合条件的成绩",
                message: "换个学期或课程性质，或清空搜索后再试",
                systemImage: "doc.text.magnifyingglass"
            )
        } else {
            LazyVStack(alignment: .leading, spacing: 24) {
                let wide = twoColumns && typeSize <= .xLarge
                GradeOverview(summary: summary, count: count, isDemo: isDemo, loading: loading, wide: wide)
                ForEach(groups) { group in
                    GradeTermSection(group: group, twoColumns: wide)
                }
            }
            .academicColumns($twoColumns)
        }
    }
}

private struct GradeOverview: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let summary: GradeSummary
    let count: Int
    let isDemo: Bool
    let loading: Bool
    let wide: Bool
    @ScaledMetric(relativeTo: .largeTitle) private var figureSize: CGFloat = 52

    var body: some View {
        let layout = wide
            ? AnyLayout(HStackLayout(spacing: 28))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 20))
        layout {
            VStack(alignment: .leading, spacing: 12) {
                metrics(summary)
                if wide { sourceNote }
            }
            .frame(maxWidth: wide ? 272 : .infinity, alignment: .leading)
            if loading {
                EmptyView()
            } else if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(ScoreBand.allCases) { band in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(band.title) \(summary.bandCounts[band] ?? 0) 门").rollingValue().font(.subheadline)
                            Text("绩点 \(band.range)").font(.caption).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            } else {
                GradeHistogram(counts: summary.bandCounts, wide: wide)
                    .frame(maxWidth: wide ? 620 : .infinity)
                    .frame(maxWidth: .infinity)
            }
            if !wide { sourceNote }
        }
        .academicCard(padding: 18, radius: 22)
    }

    private func metrics(_ summary: GradeSummary) -> some View {
        let stacked = wide || typeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        return layout {
            VStack(alignment: .leading, spacing: 0) {
                Text("平均学分绩点")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(gradePointText(summary.gpa)).rollingValue()
                        .font(.system(size: figureSize, weight: .bold, design: .rounded))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text("/ 4.0")
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }
            }
            if !stacked { Spacer(minLength: 8) }
            let facts = wide
                ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 16))
                : AnyLayout(VStackLayout(alignment: typeSize.isAccessibilitySize ? .leading : .trailing, spacing: 6))
            facts {
                GradeOverviewFact(value: loading ? "—" : "\(count)", label: "门课程")
                if let earned = summary.earnedCredits {
                    GradeOverviewFact(value: gradeNumber(earned, digits: 1), label: "学分")
                }
                if summary.failCount > 0 {
                    GradeOverviewFact(value: "\(summary.failCount)", label: "门不及格", tint: .red)
                }
            }
            .padding(.top, 4)
        }
    }

    private var sourceNote: some View {
        let source: LocalizedStringKey = isDemo
            ? "示例成绩按学校 4 分制换算"
            : "按当前筛选结果统计，绩点取自教务系统，缺失时按学校 4 分制换算"
        return Text(source)
            .font(.caption2)
            .foregroundStyle(wide ? .secondary : .tertiary)
            .transition(.asymmetric(insertion: .opacity, removal: .identity))
    }
}

private struct GradeOverviewFact: View {
    let value: String
    let label: LocalizedStringKey
    var tint: Color = .primary

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(value).rollingValue()
                .font(.system(.headline, design: .rounded))
                .foregroundStyle(tint)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// 五个绩点段的柱状分布；这一页唯一的入场动画
private struct GradeHistogram: View {
    let counts: [ScoreBand: Int]
    let wide: Bool

    @State private var grown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var barArea: CGFloat { wide ? 96 : 64 }

    var body: some View {
        let peak = max(counts.values.max() ?? 0, 1)
        HStack(alignment: .bottom, spacing: 10) {
            ForEach(ScoreBand.allCases) { band in
                let count = counts[band] ?? 0
                VStack(spacing: 6) {
                    Text("\(count)").rollingValue()
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(count > 0 ? Color.primary : Color.secondary)
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(band.color.gradient)
                        .opacity(count > 0 ? 1 : 0.22)
                        .frame(height: grown ? max(6, barArea * CGFloat(count) / CGFloat(peak)) : 6)
                        .frame(maxWidth: wide ? 48 : .infinity)
                        .frame(height: wide ? nil : barArea, alignment: .bottom)
                    Text(band.range)
                        .font(wide ? .caption.weight(.medium) : .caption2.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                // 柱子和刻度作为整体移动，避免重排时相互穿过。
                .animation(nil, value: wide)
                .frame(maxWidth: .infinity, minHeight: wide ? barArea + 52 : nil, alignment: .bottom)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(band.title) \(count) 门")
            }
        }
        .onAppear {
            guard !grown else { return }
            if reduceMotion {
                grown = true
            } else {
                withAnimation(.spring(response: 0.7, dampingFraction: 0.8).delay(0.1)) { grown = true }
            }
        }
    }
}

private struct GradeTermSection: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let group: GradeTermGroup
    let twoColumns: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10))
            layout {
                Text(group.title)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(Color.primary)
                if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
                Text("\(group.entries.count) 门").rollingValue()
                if let average = group.average {
                    Text("绩点 \(gradeNumber(average))").rollingValue()
                }
            }
            .font(.subheadline)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            if twoColumns {
                let column = GridItem(.flexible(), spacing: 14, alignment: .top)
                LazyVGrid(columns: [column, column], spacing: 12) {
                    ForEach(group.entries.indices, id: \.self) { index in
                        GradeRow(entry: group.entries[index])
                            .academicCard(padding: 0)
                    }
                }
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(group.entries.indices, id: \.self) { index in
                        VStack(spacing: 0) {
                            if index > 0 {
                                AcademicHairline().padding(.leading, 74)
                            }
                            GradeRow(entry: group.entries[index])
                        }
                    }
                }
                .academicCard(padding: 0)
            }
        }
        .id(twoColumns)
        .transition(.asymmetric(insertion: .opacity, removal: .identity))
    }
}

private struct GradeRow: View {
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    @Environment(\.dynamicTypeSize) private var typeSize
    let entry: GradeEntry

    var body: some View {
        NavigationLink {
            GradeDetail(entry: entry)
        } label: {
            HStack(spacing: 14) {
                if !typeSize.isAccessibilitySize {
                    GradeDial(entry: entry, diameter: 46, lineWidth: 4)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.course)
                        .font(.body.weight(.medium))
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                        .multilineTextAlignment(.leading)
                    if differentiate, let band = entry.band {
                        Text(band.title).font(.caption.bold()).foregroundStyle(.primary)
                    }
                    if typeSize.isAccessibilitySize {
                        Text("成绩 \(entry.score)  绩点 \(gradePointText(entry.point))").rollingValue().font(.subheadline)
                        if !entry.metaItems.isEmpty {
                            Text(entry.metaItems.joined(separator: "  ")).font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        AcademicMetaRow(items: entry.metaItems)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(AcademicPressableStyle())
        .accessibilityLabel(Text(verbatim: entry.course))
        .accessibilityInputLabels([Text(verbatim: entry.course), Text("\(entry.course)成绩")])
        .accessibilityValue(Text(verbatim: ([String(localized: "成绩 \(entry.score)"),
                                             String(localized: "绩点 \(gradePointText(entry.point))")] + [entry.band?.title].compactMap { $0 } + entry.metaItems)
            .joined(separator: "，")))
    }
}

/// 绩点表盘：圆环按绩点在 4 分制中的位置填充、按绩点段着色，中间是课程绩点
private struct GradeDial: View {
    let entry: GradeEntry
    let diameter: CGFloat
    let lineWidth: CGFloat
    var animated = false

    var body: some View {
        AcademicRing(
            progress: entry.dialProgress,
            lineWidth: lineWidth,
            tint: entry.band?.color ?? .secondary,
            animated: animated
        ) {
            Text(entry.point.map { gradeNumber($0) } ?? "—").rollingValue()
                .font(.system(size: diameter * 0.3, weight: .bold, design: .rounded))
                .foregroundStyle(AcademicInk(tint: entry.tone.color))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .padding(.horizontal, lineWidth + 2)
        }
        .frame(width: diameter, height: diameter)
        .accessibilityLabel("绩点 \(gradePointText(entry.point))")
    }
}

// MARK: - 详情

private struct GradeDetail: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let entry: GradeEntry

    var body: some View {
        AcademicDetailPage(title: entry.course, fields: entry.fields) {
            VStack(spacing: 14) {
                GradeDial(entry: entry, diameter: 150, lineWidth: 12, animated: true)
                    .padding(.bottom, 4)
                Text(entry.course)
                    .font(.title3.weight(.bold))
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                    : AnyLayout(HStackLayout(spacing: 6))
                layout {
                    if let band = entry.band {
                        AcademicTag(band.title, color: band.color)
                    }
                    AcademicTag(String(localized: "成绩 \(entry.score)"), color: .secondary)
                }
                AcademicMetaRow(items: entry.detailMetaItems)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .academicCard(padding: 20, radius: 24, glow: entry.band?.color)
        }
    }
}
