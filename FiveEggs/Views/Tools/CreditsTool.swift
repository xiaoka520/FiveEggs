import SwiftUI
import WUSTFoundation

// MARK: - 学分进度
//
// 顶部的大圆环是“有几个课程分类已经达标”，旁边是已获学分；
// 每个课程分类是一块带小圆环的卡片，通选课用进度条，
// 课程明细可以按“已通过 / 在修 / 未通过”快速筛选，学分画成一枚“学分币”。

enum CreditRefreshIssue: String {
    case session, report, other

    init?(_ error: Error) {
        guard let failure = error as? WUSTFailure, failure.code == .unexpectedContent else { return nil }
        switch (failure.operation, failure.fieldPath) {
        case (.teaching, ["sessionPage"]): self = .session
        case (.credits, ["creditPage"]): self = .report
        default: self = .other
        }
    }

    var message: String {
        switch self {
        case .session: String(localized: "教务会话校验页返回了无法识别的内容。")
        case .report: String(localized: "教务系统返回了 JSON，无法读取学分表格。")
        case .other: String(localized: "教务系统返回的内容无法识别。")
        }
    }

    nonisolated static func record(_ event: WUSTDiagnosticEvent) {
        guard let status = event.status else { return }
        AppDebug.log("credits.response id=\(event.id) status=\(status) shape=\(String(describing: event.actual)) mime=\(String(describing: event.declared)) retries=\(event.retryCount)")
    }
}

struct CreditsTool: View {
    let campus: CampusSession?

    var body: some View {
        ScrollView {
            CachedToolQuery(metricKey: "credits.v2", query: true, load: { _ in
                guard let campus else { return try ReviewSamples.credits() }
                return try await campus.readCredits()
            }) { progress in
                let stats: CreditStats? = progress?.pastSemesterStatistics.flatMap { stats -> CreditStats? in
                    guard stats.completedCredits != nil || stats.completedCourseCount != nil ||
                          stats.failedCourseCount != nil else { return nil }
                    return CreditStats(
                        completedCredits: credit(stats.completedCredits),
                        completedCourses: stats.completedCourseCount.map { String($0) },
                        failedCourses: stats.failedCourseCount.map { String($0) },
                        hasFailures: (stats.failedCourseCount ?? 0) > 0
                    )
                }
                let courses: [CreditCourse] = progress?.courses.map { course in
                    let status = academicText(course.status)
                    return CreditCourse(
                        name: course.courseName,
                        term: academicText(course.termID),
                        nature: academicText(course.courseNature),
                        status: campus == nil ? status.map { Bundle.main.localizedString(forKey: $0, value: nil, table: nil) } : status,
                        tone: status.map { AcademicTone(status: $0) } ?? .muted,
                        credits: course.credits
                    )
                } ?? []
                CreditsBoard(
                    stats: progress == nil ? CreditStats(completedCredits: "—", completedCourses: nil,
                                                         failedCourses: nil, hasFailures: false) : stats,
                    categories: progress?.courseCategories.map { CreditGoal($0) } ?? [],
                    electives: progress?.generalElectives.map { CreditGoal($0) } ?? [],
                    courses: courses
                )
            }
            .padding(16)
            .desktopToolWidth()
        }
        .academicPage()
        .navigationTitle("学分进度")
    }
}

// MARK: - 数据

private struct CreditStats {
    let completedCredits: String
    let completedCourses: String?
    let failedCourses: String?
    let hasFailures: Bool
}

private struct CreditGoal {
    let name: String
    let earned: Decimal?
    let required: Decimal?

    init(_ category: CreditCategoryProgress) {
        name = category.name
        earned = category.earnedCredits
        required = category.requiredCredits
    }

    var ratio: Double? { AcademicCredit.ratio(earned, required) }
    var isDone: Bool { AcademicCredit.completed(earned, required) }

    var percentText: String {
        guard let ratio else { return "—" }
        return "\(Int((ratio * 100).rounded()))%"
    }

    var remainingText: String? {
        if required == 0 { return String(localized: "无最低学分要求") }
        if isDone { return String(localized: "已达标") }
        return AcademicCredit.remaining(earned, required).map { String(localized: "还差 \(credit($0)) 学分") }
    }
}

private struct CreditCourse {
    let name: String
    let term: String?
    let nature: String?
    let status: String?
    let tone: AcademicTone
    let credits: Decimal?
}

private enum CreditCourseFilter: CaseIterable, Hashable {
    case all, passed, inProgress, failed, other

    var title: String {
        switch self {
        case .all: return String(localized: "全部")
        case .passed: return String(localized: "已通过")
        case .inProgress: return String(localized: "在修")
        case .failed: return String(localized: "未通过")
        case .other: return String(localized: "其他")
        }
    }

    func includes(_ tone: AcademicTone) -> Bool {
        switch self {
        case .all: return true
        case .passed: return tone == .positive
        case .inProgress: return tone == .accent
        case .failed: return tone == .negative
        case .other: return ![AcademicTone.positive, .accent, .negative].contains(tone)
        }
    }
}

// MARK: - 页面

private struct CreditsBoard: View {
    let stats: CreditStats?
    let categories: [CreditGoal]
    let electives: [CreditGoal]
    let courses: [CreditCourse]

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 28) {
            CreditsOverview(stats: stats, categories: categories)

            if !categories.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    AcademicSectionHeader(title: "课程分类", detail: String(localized: "\(categories.count) 类"))
                    AcademicTwoColumnGrid(categories) { goal in
                        CreditGoalTile(goal: goal)
                    }
                }
            }

            if !electives.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    AcademicSectionHeader(title: "通选课")
                    VStack(spacing: 18) {
                        ForEach(electives.indices, id: \.self) { index in
                            AcademicProgressRow(
                                title: electives[index].name,
                                earned: electives[index].earned,
                                required: electives[index].required
                            )
                        }
                    }
                    .academicCard()
                }
            }

            CreditCourseSection(courses: courses)
        }
    }
}

private struct CreditsOverview: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let stats: CreditStats?
    let categories: [CreditGoal]

    @ScaledMetric(relativeTo: .largeTitle) private var figureSize: CGFloat = 44

    var body: some View {
        let measurable = categories.filter { $0.ratio != nil }
        let done = measurable.filter { $0.isDone }.count
        let allDone = !measurable.isEmpty && done == measurable.count
        let pendingText = allDone ? String(localized: "所有分类都已达标") : String(localized: "还有 \(measurable.count - done) 个分类未达标")
        if stats != nil || !measurable.isEmpty {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                : AnyLayout(HStackLayout(alignment: .center, spacing: 20))
            layout {
                if typeSize.isAccessibilitySize && !measurable.isEmpty {
                    Text("分类达标 \(done)/\(measurable.count)").rollingValue().font(.headline)
                } else if !measurable.isEmpty {
                    AcademicRing(
                        progress: Double(done) / Double(measurable.count),
                        lineWidth: 11,
                        tint: allDone ? .green : .accentColor,
                        animated: true
                    ) {
                        VStack(spacing: 1) {
                            Text("\(done)/\(measurable.count)").rollingValue()
                                .font(.system(.title3, design: .rounded).weight(.bold))
                            Text("分类达标")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 108, height: 108)
                    .accessibilityElement(children: .combine)
                }
                VStack(alignment: .leading, spacing: 10) {
                    if let stats {
                        VStack(alignment: .leading, spacing: 0) {
                            Text("已获得学分")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text(stats.completedCredits).rollingValue()
                                .font(.system(size: figureSize, weight: .bold, design: .rounded))
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            CreditsFact(value: stats.completedCourses ?? "—", label: "门课程已完成")
                            CreditsFact(
                                value: stats.failedCourses ?? "—", label: "门不及格",
                                tint: stats.hasFailures ? .red : .primary
                            )
                        }
                    } else {
                        Text(pendingText).rollingValue()
                            .font(.headline)
                    }
                }
                Spacer(minLength: 0)
            }
            .academicCard(padding: 18, radius: 22)
        }
    }
}

private struct CreditsFact: View {
    let value: String
    let label: LocalizedStringKey
    var tint: Color = .primary

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(value).rollingValue()
                .font(.system(.subheadline, design: .rounded).weight(.bold))
                .foregroundStyle(tint)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct CreditGoalTile: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let goal: CreditGoal

    private var showsFullRing: Bool {
        goal.required == 0 || goal.isDone
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AcademicRing(progress: showsFullRing ? 1 : (goal.ratio ?? 0), lineWidth: 5, tint: showsFullRing ? .green : .accentColor) {
                if showsFullRing {
                    Image(systemName: "checkmark")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.green)
                } else {
                    Text(goal.percentText).rollingValue()
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .frame(width: 50, height: 50)

            Text(goal.name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(credit(goal.earned)).rollingValue()
                        .font(.system(.title3, design: .rounded).weight(.bold))
                    if goal.required == 0 {
                        Text("学分").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("/ \(credit(goal.required))").rollingValue()
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if let remaining = goal.remainingText {
                    Text(remaining).rollingValue()
                        .font(.caption2)
                        .foregroundStyle(goal.isDone ? Color.green : Color.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .academicCard(padding: 14, radius: 16)
        .accessibilityElement(children: .combine)
    }
}

private struct CreditCourseSection: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let courses: [CreditCourse]
    @State private var filter: CreditCourseFilter = .all

    var body: some View {
        let available = CreditCourseFilter.allCases.filter { option in
            option == .all || courses.contains { option.includes($0.tone) }
        }
        let active = available.contains(filter) ? filter : .all
        let visible = courses.filter { active.includes($0.tone) }

        VStack(alignment: .leading, spacing: 12) {
            AcademicSectionHeader(title: "课程明细", detail: String(localized: "\(courses.count) 门"))
            if courses.isEmpty {
                AcademicEmptyState(title: "还没有课程记录", systemImage: "books.vertical")
                    .academicCard(padding: 0)
            } else {
                // 只有“全部”加一种状态时，筛选没有意义
                if available.count > 2 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(available, id: \.self) { option in
                                Button {
                                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { filter = option }
                                } label: {
                                    AcademicChipLabel(
                                        text: "\(option.title) \(courses.filter { option.includes($0.tone) }.count)",
                                        isActive: active == option
                                    )
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(active == option ? .isSelected : [])
                            }
                        }
                        .padding(.horizontal, 2)
                    }
                }
                LazyVStack(spacing: 0) {
                    ForEach(Array(visible.enumerated()), id: \.offset) { index, course in
                        if index > 0 {
                            AcademicHairline().padding(.leading, 70)
                        }
                        CreditCourseRow(course: course)
                    }
                }
                .academicCard(padding: 0)
            }
        }
    }
}

private struct CreditCourseRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let course: CreditCourse

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            if typeSize.isAccessibilitySize {
                Text("\(credit(course.credits)) 学分").rollingValue().font(.caption)
            } else {
                CreditCoin(value: credit(course.credits))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(course.name)
                    .font(.body.weight(.medium))
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                AcademicMetaRow(items: [academicTermName(course.term), course.nature].compactMap { $0 })
            }
            Spacer(minLength: 8)
            if let status = course.status {
                AcademicTag(status, tone: course.tone)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }
}

/// 学分币：一门课值多少学分，一眼能扫完一整列
private struct CreditCoin: View {
    let value: String

    var body: some View {
        VStack(spacing: -1) {
            Text(value).rollingValue()
                .font(.system(.callout, design: .rounded).weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text("学分")
                .font(.system(size: 9, weight: .semibold))
                .opacity(0.75)
        }
        .foregroundStyle(.tint)
        .padding(.horizontal, 4)
        .frame(width: 44, height: 44)
        .background(Circle().fill(Color.accentColor.opacity(0.1)))
        .overlay { Circle().strokeBorder(Color.accentColor.opacity(0.28), lineWidth: 1) }
        .accessibilityElement(children: .combine)
    }
}
