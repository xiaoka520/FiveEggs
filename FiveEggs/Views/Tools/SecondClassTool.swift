import SwiftUI
import WUSTFoundation

// MARK: - 第二课堂
//
// 每个分类是一枚徽章：外圈是完成进度，达标后徽章点亮。
// 点徽章会滚到下面对应的分类卡片，卡片里拆开必修 / 选修的完成情况。

struct SecondClassTool: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let campus: CampusSession?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                CachedToolQuery(key: "second-class", query: true, load: { _ in try await campus?.fetchSecondClassTranscript() ?? ReviewSamples.secondClass() }) { transcript in
                    let categories: [SecondClassCategory] = transcript.categories.map { category in
                        SecondClassCategory(
                            name: category.name,
                            earned: category.earnedCredits,
                            required: category.requiredCredits,
                            requirements: category.requirements.map { requirement in
                                SecondClassRequirement(
                                    title: requirement.kind == .required ? String(localized: "必修") : String(localized: "选修"),
                                    earned: requirement.earnedCredits,
                                    required: requirement.requiredCredits
                                )
                            }
                        )
                    }
                    SecondClassBoard(
                        earned: credit(transcript.earnedCredits),
                        evaluation: academicText(transcript.evaluation),
                        categories: categories,
                        onSelect: { index in
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) {
                                proxy.scrollTo(SecondClassBoard.anchor(for: index), anchor: .top)
                            }
                        }
                    )
                }
                .padding(16)
                .desktopToolWidth()
            }
            .academicPage()
        }
        .navigationTitle("第二课堂")
    }
}

// MARK: - 数据

private struct SecondClassRequirement {
    let title: String
    let earned: Decimal?
    let required: Decimal?
}

private struct SecondClassCategory {
    let name: String
    let earned: Decimal?
    let required: Decimal?
    let requirements: [SecondClassRequirement]

    var ratio: Double? { AcademicCredit.ratio(earned, required) }
    var isDone: Bool { AcademicCredit.completed(earned, required) }

    var statusText: String {
        if isDone { return String(localized: "已达标") }
        if let remaining = AcademicCredit.remaining(earned, required) { return String(localized: "还差 \(credit(remaining)) 学分") }
        return String(localized: "暂无要求学分")
    }

    /// 按分类名里的关键词挑一个图标，认不出时用星星
    var symbol: String {
        let rules: [(keywords: [String], symbol: String)] = [
            (["社团", "工作", "履历", "组织"], "person.3.fill"),
            (["思想", "政治", "党"], "flag.fill"),
            (["创新", "创业", "科创", "科技", "学术", "科研", "竞赛"], "lightbulb.fill"),
            (["志愿", "公益", "服务"], "heart.fill"),
            (["实践", "社会", "调研"], "figure.walk"),
            (["文体", "文化", "艺术", "文艺"], "theatermasks.fill"),
            (["体育", "运动", "健康"], "sportscourt.fill"),
            (["技能", "证书", "能力"], "wrench.and.screwdriver.fill"),
            (["讲座", "报告"], "mic.fill"),
            (["劳动"], "hammer.fill"),
            (["阅读", "读书"], "book.fill")
        ]
        return rules.first { rule in rule.keywords.contains { name.contains($0) } }?.symbol ?? "star.fill"
    }
}

// MARK: - 页面

private struct SecondClassBoard: View {
    let earned: String
    let evaluation: String?
    let categories: [SecondClassCategory]
    let onSelect: (Int) -> Void

    static func anchor(for index: Int) -> String { "second-class-category-\(index)" }

    var body: some View {
        let lit = categories.filter { $0.isDone }.count
        LazyVStack(alignment: .leading, spacing: 20) {
            SecondClassHeadline(earned: earned, evaluation: evaluation, lit: lit, total: categories.count)

            if categories.isEmpty {
                AcademicEmptyState(
                    title: "还没有第二课堂分类",
                    message: "参加活动并通过审核后，学分会出现在这里",
                    systemImage: "rosette"
                )
                .academicCard(padding: 0)
            } else {
                SecondClassBadgeWall(categories: categories, onSelect: onSelect)

                AcademicSectionHeader(title: "分类明细")
                    .padding(.top, 8)
                ForEach(categories.indices, id: \.self) { index in
                    SecondClassCategoryCard(category: categories[index])
                        .id(Self.anchor(for: index))
                }
            }
        }
    }
}

private struct SecondClassHeadline: View {
    let earned: String
    let evaluation: String?
    let lit: Int
    let total: Int

    @ScaledMetric(relativeTo: .largeTitle) private var figureSize: CGFloat = 64

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(earned)
                    .font(.system(size: figureSize, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text("学分")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if let evaluation {
                    AcademicTag(evaluation, tone: AcademicTone(status: evaluation))
                }
            }
            if total > 0 {
                Text("已点亮 \(lit) / \(total) 枚徽章")
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
    }
}

private struct SecondClassBadgeWall: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let categories: [SecondClassCategory]
    let onSelect: (Int) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 240 : 92), spacing: 12)], spacing: 20) {
            ForEach(categories.indices, id: \.self) { index in
                Button {
                    onSelect(index)
                } label: {
                    SecondClassBadge(category: categories[index])
                }
                .buttonStyle(AcademicPressableStyle())
                .accessibilityHint("查看这个分类的明细")
            }
        }
        .academicCard(padding: 18, radius: 22)
    }
}

/// 徽章：外圈是进度，达标后内圈点亮成暖色
private struct SecondClassBadge: View {
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var typeSize
    let category: SecondClassCategory

    var body: some View {
        VStack(spacing: 8) {
            AcademicRing(
                progress: category.ratio ?? 0,
                lineWidth: 4,
                tint: category.isDone ? .orange : .accentColor
            ) {
                Image(systemName: differentiate && category.isDone ? "checkmark" : category.symbol)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(category.isDone ? (contrast == .increased ? Color.black : Color.white) : Color.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background {
                        Circle().fill(category.isDone
                            ? AnyShapeStyle(LinearGradient(colors: contrast == .increased ? [.yellow, .yellow] : [.orange, .pink], startPoint: .topLeading, endPoint: .bottomTrailing))
                            : AnyShapeStyle(Color.secondary.opacity(0.12)))
                    }
                    .padding(6)
            }
            .frame(width: 70, height: 70)

            Text(category.name)
                .font(.caption.weight(.semibold))
                .multilineTextAlignment(.center)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
            Text("\(credit(category.earned)) / \(credit(category.required))")
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityValue(category.statusText)
    }
}

private struct SecondClassCategoryCard: View {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var typeSize
    let category: SecondClassCategory

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
            layout {
                Image(systemName: category.symbol)
                    .font(typeSize.isAccessibilitySize ? .system(size: 21) : .headline)
                    .foregroundStyle(category.isDone ? (contrast == .increased ? Color.black : Color.white) : Color.accentColor)
                    .frame(width: 38, height: 38)
                    .background {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(category.isDone ? Color.orange : Color.accentColor.opacity(0.12))
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(category.name)
                        .font(.headline)
                    Text(category.statusText)
                        .font(.caption)
                        .foregroundStyle(category.isDone ? (contrast == .increased ? Color.primary : Color.green) : Color.secondary)
                }
                Spacer(minLength: 8)
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(credit(category.earned))
                        .font(.system(.title3, design: .rounded).weight(.bold))
                        .monospacedDigit()
                    Text("/ \(credit(category.required))")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            if let ratio = category.ratio {
                AcademicProgressBar(ratio: ratio, tint: category.isDone ? .green : .accentColor, height: 10)
            }
            if !category.requirements.isEmpty {
                AcademicHairline()
                VStack(spacing: 14) {
                    ForEach(category.requirements.indices, id: \.self) { index in
                        AcademicProgressRow(
                            title: category.requirements[index].title,
                            earned: category.requirements[index].earned,
                            required: category.requirements[index].required,
                            compact: true
                        )
                    }
                }
            }
        }
        .academicCard(radius: 20)
        .accessibilityElement(children: .contain)
    }
}
