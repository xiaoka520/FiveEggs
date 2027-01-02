import SwiftUI
import WUSTFoundation

// MARK: - 考试安排
//
// 每场考试是一张“准考证”：上半截是课程和时间，打孔线下面是票根（校区 / 考场 / 座位）。
// 能从时间文本里认出日期时，会按“下一场 → 接下来 → 已结束”排序，并给下一场一个倒计时；
// 认不出的放进“时间待定”，原样展示接口给的文本。

struct ExamsTool: View {
    let campus: CampusSession?
    #if DEBUG || FIVE_EGGS_BENCHMARK
    static var emptyFixture: some View { ExamBoard(exams: []) }
    #endif
    @AppStorage(TimetableCampus.storageKey) private var defaultCampus = TimetableCampus.huangjiahu
    @State private var term = ""
    @State private var category = ""
    @State private var initializedCategory = false
    @State private var hasNoTerms = false
    @State private var draft: CustomExam?
    @State private var selectedExamID: UUID?
    @State private var customOnly = false

    private var customEntries: [ExamEntry] {
        (campus?.customExams.entries ?? []).compactMap { item in
            guard customOnly || term.isEmpty || item.term.isEmpty || item.term == term else { return nil }
            return ExamEntry(item.arrangement, customAction: { selectedExamID = item.id })
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            AcademicFilterBar {
                if let store = campus?.customExams, !store.entries.isEmpty {
                    Button { customOnly.toggle() } label: {
                        AcademicChipLabel(text: String(localized: "自定义考试"), systemImage: "pencil", isActive: customOnly)
                    }
                    .buttonStyle(.plain)
                }
                CachedToolQuery(key: "exams.options.v2", query: true, load: { _ in try await campus?.readExamOptions() ?? ReviewSamples.examOptions }) { options in
                    HStack(spacing: 8) {
                        AcademicFilterMenu(
                            title: "学期", systemImage: "calendar", allTitle: nil,
                            options: Array(options.terms),
                            id: \.id, name: \.name, selection: $term
                        )
                        if !options.categories.isEmpty {
                            AcademicFilterMenu(
                                title: "考试类别", systemImage: "line.3.horizontal.decrease", allTitle: nil,
                                options: options.categories.map { option in
                                    option.id.isEmpty ? ExamOption(id: option.id, name: "全部") : option
                                },
                                id: \.id, name: \.name, selection: $category
                            )
                        }
                    }
                    .disabled(customOnly)
                    .onChange(of: options.terms, initial: true) {
                        hasNoTerms = options.terms.isEmpty
                        if term.isEmpty || !options.terms.contains(where: { $0.id == term }) {
                            term = options.selectedTermID ?? options.terms.first?.id ?? ""
                        }
                    }
                    .onChange(of: options.categories, initial: true) {
                        let ids = options.categories.map(\.id)
                        guard !ids.isEmpty else { category = ""; return }
                        // The empty ID is a real selection ("全部"), not an unset filter.
                        guard !initializedCategory || !ids.contains(category) else { return }
                        category = options.selectedCategoryID.flatMap { ids.contains($0) ? $0 : nil } ?? ids[0]
                        initializedCategory = true
                    }
                }
            }
            .desktopToolWidth(1040)
            ScrollView {
                VStack(spacing: 0) {
                    if campus?.customExams.readFailed == true {
                        Text("无法读取自定义考试").foregroundStyle(.secondary)
                    }
                    if customOnly || (term.isEmpty && !customEntries.isEmpty) {
                        ExamBoard(exams: customEntries)
                    } else if !term.isEmpty {
                        CachedToolQuery(metricKey: "exams.schedule", query: ExamQuery(termID: term, categoryID: category.isEmpty ? nil : category),
                                        load: { query in try await campus?.readExamSchedule(query) ?? ReviewSamples.exams(query) }) { schedule in
                            ExamBoard(exams: (schedule?.arrangements.map { ExamEntry($0) } ?? []) + customEntries, loading: schedule == nil)
                        }
                    } else if hasNoTerms {
                        AcademicEmptyState(
                            title: "暂无可查询学期",
                            message: "教务系统还没有开放考试安排查询",
                            systemImage: "calendar.badge.exclamationmark"
                        )
                    }
                }
                .padding(16)
                .desktopToolWidth(1040)
            }
        }
        .academicPage()
        .navigationTitle("考试安排")
        .toolbar {
            if let campus {
                ToolbarItem(placement: .primaryAction) {
                    Button("添加考试", systemImage: "plus") { draft = CustomExam(term: term, campus: defaultCampus) }
                        .disabled(campus.customExams.readFailed)
                }
            }
        }
        .navigationDestination(item: $selectedExamID) { id in
            if let campus { CustomExamDetail(store: campus.customExams, id: id) }
        }
        .sheet(item: $draft) { exam in
            if let campus { CustomExamForm(store: campus.customExams, draft: exam) }
        }
        .onChange(of: campus?.customExams.entries.isEmpty) {
            if campus?.customExams.entries.isEmpty == true { customOnly = false }
        }
        #if !os(macOS)
        .fiveEggsInlineTitle()
        #endif
    }
}

// MARK: - 数据

private struct ExamEntry {
    let course: String
    let time: String?
    let campus: String?
    let location: String?
    let seat: String?
    let fields: [(name: String, value: String)]
    let timing: ExamTiming?

    let customAction: (() -> Void)?

    init(_ exam: ExamArrangement, customAction: (() -> Void)? = nil) {
        course = exam.courseName
        time = academicText(exam.timeText)
        campus = academicText(exam.campus)
        location = TimetableClassroom.resolvedName(exam.location)
        seat = academicText(exam.seatNumber).flatMap { ["—", "-", "--"].contains($0) ? nil : $0 }
        fields = exam.fields.map { (name: $0.name, value: $0.value) }
        timing = ExamTiming(time, range: exam.timeRange)
        self.customAction = customAction
    }
}

private struct ExamBadge {
    let text: String
    let tone: AcademicTone
}

private struct ExamCountdown {
    let value: String
    let unit: String
}

/// 从教务系统的时间文本里尽力解析出开始、结束时间（北京时间）。
/// 兼容 “2024-01-08 14:00-16:00”“2024年1月8日(星期一) 14:00~16:00” 等写法；
/// 认不出日期时返回 nil。
struct ExamTiming {
    enum Phase { case upcoming, ongoing, finished }

    let start: Date
    let end: Date
    /// 文本里是否带具体钟点；只有日期时按整天处理
    let hasClock: Bool

    private static let datePattern = try! NSRegularExpression(
        pattern: #"(\d{4})\s*[-/.年]\s*(\d{1,2})\s*[-/.月]\s*(\d{1,2})"#
    )
    private static let clockPattern = try! NSRegularExpression(
        pattern: #"(\d{1,2})\s*[:：]\s*(\d{2})"#
    )

    init?(_ text: String?, range: ExamTimeRange? = nil) {
        // Use the same interval as Calendar and Watch, including custom exam edits.
        if let range {
            guard range.start < range.end else { return nil }
            start = range.start
            end = range.end
            hasClock = true
            return
        }
        guard let text else { return nil }
        let source = text as NSString
        let whole = NSRange(location: 0, length: source.length)
        let calendar = AcademicCalendar.shanghai

        guard let dateMatch = Self.datePattern.firstMatch(in: text, range: whole),
              let year = Self.number(in: source, dateMatch, group: 1),
              let month = Self.number(in: source, dateMatch, group: 2),
              let day = Self.number(in: source, dateMatch, group: 3),
              year > 0,
              DateComponents(year: year, month: month, day: day).isValidDate(in: calendar),
              let dayStart = calendar.date(from: DateComponents(year: year, month: month, day: day))
        else { return nil }

        let clocks = Self.clockPattern.matches(in: text, range: whole)
        let minutes: [Int] = clocks.compactMap { match -> Int? in
            guard let hour = ExamTiming.number(in: source, match, group: 1),
                  let minute = ExamTiming.number(in: source, match, group: 2),
                  hour < 24, minute < 60
            else { return nil }
            return hour * 60 + minute
        }

        guard minutes.count == clocks.count, minutes.count <= 2 else { return nil }
        let start = dayStart.addingTimeInterval(TimeInterval((minutes.first ?? 0) * 60))
        var end: Date
        if minutes.count > 1 {
            end = dayStart.addingTimeInterval(TimeInterval(minutes[1] * 60))
        } else if minutes.isEmpty {
            end = dayStart.addingTimeInterval(24 * 3600)
        } else {
            end = start.addingTimeInterval(2 * 3600)
        }
        guard end > start else { return nil }

        self.start = start
        self.end = end
        self.hasClock = !minutes.isEmpty
    }

    private static func number(in source: NSString, _ match: NSTextCheckingResult, group: Int) -> Int? {
        let range = match.range(at: group)
        guard range.location != NSNotFound else { return nil }
        return Int(source.substring(with: range))
    }

    // MARK: 展示

    /// “1月8日 周一”
    var dateText: String {
        let parts = AcademicCalendar.shanghai.dateComponents([.month, .day, .weekday], from: start)
        let weekday = parts.weekday.map { TimetableWeekGrid.weekdayTitles[($0 + 5) % 7] } ?? ""
        return String(localized: "\(parts.month ?? 0)月\(parts.day ?? 0)日 \(weekday)")
    }

    /// “14:00 – 16:00”；没有钟点时为 nil
    var clockText: String? {
        guard hasClock else { return nil }
        return "\(Self.clock(start)) – \(Self.clock(end))"
    }

    private static func clock(_ date: Date) -> String {
        let parts = AcademicCalendar.shanghai.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    // MARK: 状态

    func phase(at now: Date) -> Phase {
        if now < start { return .upcoming }
        return now < end ? .ongoing : .finished
    }

    /// 距开考的自然日数（按北京时间的日期算，不是按 24 小时取整）
    func daysUntilStart(from now: Date) -> Int {
        let calendar = AcademicCalendar.shanghai
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: start)).day ?? 0
    }

    fileprivate func badge(at now: Date) -> ExamBadge {
        switch phase(at: now) {
        case .finished:
            return ExamBadge(text: String(localized: "已结束"), tone: .muted)
        case .ongoing:
            return ExamBadge(text: hasClock ? String(localized: "考试中") : String(localized: "今天"), tone: .negative)
        case .upcoming:
            let days = daysUntilStart(from: now)
            switch days {
            case ...0: return ExamBadge(text: String(localized: "今天"), tone: .negative)
            case 1: return ExamBadge(text: String(localized: "明天"), tone: .warning)
            case 2: return ExamBadge(text: String(localized: "后天"), tone: .warning)
            default: return ExamBadge(text: String(localized: "\(days) 天后"), tone: days <= 7 ? .accent : .muted)
            }
        }
    }

    fileprivate func countdown(at now: Date) -> ExamCountdown {
        switch phase(at: now) {
        case .finished:
            return ExamCountdown(value: "—", unit: String(localized: "已结束"))
        case .ongoing:
            return hasClock
                ? ExamCountdown(value: String(localized: "考试中"), unit: String(localized: "\(Self.clock(end)) 结束"))
                : ExamCountdown(value: String(localized: "今天"), unit: String(localized: "开考"))
        case .upcoming:
            let days = daysUntilStart(from: now)
            if days >= 1 { return ExamCountdown(value: "\(days)", unit: String(localized: "天后开考")) }
            let minutes = max(1, Int(start.timeIntervalSince(now) / 60))
            if minutes >= 60 { return ExamCountdown(value: "\(minutes / 60)", unit: String(localized: "小时后开考")) }
            return ExamCountdown(value: "\(minutes)", unit: String(localized: "分钟后开考"))
        }
    }
}

// MARK: - 列表

private struct ExamBoard: View {
    let exams: [ExamEntry]
    var loading = false

    var body: some View {
        if exams.isEmpty && !loading {
            AcademicEmptyState(
                title: "这个学期没有考试安排",
                message: "考试安排一般在考试周前两三周发布，可以换个类别或晚些再来看",
                systemImage: "checkmark.seal"
            )
        } else {
            TimelineView(.everyMinute) { context in
                ExamBoardContent(exams: exams, now: context.date, loading: loading)
            }
        }
    }
}

private struct ExamBoardContent: View {
    let exams: [ExamEntry]
    let now: Date
    let loading: Bool

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var twoColumns = false

    private func tickets(_ entries: [ExamEntry], highlightFirst: Bool = false) -> some View {
        let count = twoColumns && typeSize <= .xLarge ? 2 : 1
        let column = GridItem(.flexible(), spacing: 14, alignment: .top)
        return LazyVGrid(columns: Array(repeating: column, count: count), spacing: 14) {
            ForEach(Array(entries.enumerated()), id: \.offset) { index, exam in
                ExamTicket(exam: exam, now: now, prominent: highlightFirst && index == 0)
            }
        }
    }

    var body: some View {
        let upcoming = exams
            .filter { exam in exam.timing.map { $0.end > now } ?? false }
            .sorted { ($0.timing?.start ?? .distantFuture) < ($1.timing?.start ?? .distantFuture) }
        let finished = exams
            .filter { exam in exam.timing.map { $0.end <= now } ?? false }
            .sorted { ($0.timing?.start ?? .distantPast) > ($1.timing?.start ?? .distantPast) }
        let undated = exams.filter { $0.timing == nil }

        LazyVStack(alignment: .leading, spacing: 14) {
            ExamSeasonHeader(finished: finished.count, total: exams.count, loading: loading)

            if !upcoming.isEmpty {
                tickets(upcoming, highlightFirst: true)
            }

            if !undated.isEmpty {
                AcademicSectionHeader(title: "时间待定", detail: String(localized: "\(undated.count) 场"))
                    .padding(.top, 10)
                tickets(undated)
            }

            if !finished.isEmpty {
                AcademicSectionHeader(title: "已结束", detail: String(localized: "\(finished.count) 场"))
                    .padding(.top, 10)
                tickets(finished)
            }
        }
        .academicColumns($twoColumns)
    }
}

/// 考试季进度：还剩几场 + 一串格子，每考完一场点亮一格
private struct ExamSeasonHeader: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let finished: Int
    let total: Int
    let loading: Bool

    var body: some View {
        let remaining = total - finished
        let headline = remaining > 0 ? String(localized: "还剩 \(remaining) 场") : String(localized: "全部考完了")
        VStack(alignment: .leading, spacing: 10) {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
            layout {
                Text(loading ? "—" : headline).rollingValue()
                    .font(.title2.weight(.bold))
                (loading ? Text("—") : Text("共 \(total) 场")).rollingValue()
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .monospacedDigit()
            if !loading && total <= 24 {
                HStack(spacing: 4) {
                    ForEach(0..<total, id: \.self) { index in
                        Capsule()
                            .fill(index < finished ? Color.accentColor : Color.accentColor.opacity(0.15))
                            .frame(height: 6)
                    }
                }
                .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 6)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 准考证

private struct ExamTicket: View {
    let exam: ExamEntry
    let now: Date
    var prominent = false

    var body: some View {
        let face = ExamTicketFace(exam: exam, now: now, prominent: prominent)
            .accessibilityElement(children: .combine)
        Group {
            if let open = exam.customAction {
                Button(action: open) { face }
            } else {
                NavigationLink { ExamDetail(exam: exam) } label: { face }
            }
        }
        .buttonStyle(AcademicPressableStyle())
        .accessibilityIdentifier("exams.ticket")
    }
}

private struct ExamTicketFace: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.appPalette) private var palette
    let exam: ExamEntry
    let now: Date
    var prominent = false

    var body: some View {
        let isFinished = exam.timing?.phase(at: now) == .finished
        let hasStub = exam.campus != nil || exam.location != nil || exam.seat != nil
        VStack(spacing: 0) {
            ExamTicketHead(exam: exam, now: now, prominent: prominent)
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.fiveEggsSecondarySystemGroupedBackground,
                            in: ExamTicketPaper(perforation: hasStub ? .bottom : nil))
            if hasStub {
                ExamTicketStub(exam: exam, prominent: prominent)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 16)
                    .background(prominent ? palette.buttonFill : Color.fiveEggsSecondarySystemGroupedBackground,
                                in: ExamTicketPaper(perforation: .top))
                    .overlay(alignment: .top) {
                        ExamDashedLine()
                            .stroke(prominent ? Color.white.opacity(0.55) : Color.fiveEggsSeparator,
                                    style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                            .padding(.horizontal, ExamTicketPaper.radius * 2)
                            .frame(height: 1)
                            .frame(height: 0)
                            .accessibilityHidden(true)
                    }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .compositingGroup()
        .shadow(color: Color.black.opacity(isFinished ? 0 : 0.07), radius: 10, x: 0, y: 4)
        .overlay(alignment: .topTrailing) {
            if isFinished && !typeSize.isAccessibilitySize {
                ExamDoneStamp()
                    .padding(.top, 14)
                    .padding(.trailing, 14)
            }
        }
        .opacity(isFinished && contrast != .increased ? (scheme == .dark ? 0.9 : 0.8) : 1)
    }
}

private struct ExamTicketHead: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let exam: ExamEntry
    let now: Date
    let prominent: Bool

    @ScaledMetric(relativeTo: .largeTitle) private var countdownSize: CGFloat = 44

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        layout {
            VStack(alignment: .leading, spacing: 8) {
                if exam.customAction != nil {
                    Label("自定义考试", systemImage: "pencil").font(.caption).foregroundStyle(.secondary)
                }
                Text(exam.course)
                    .font(prominent ? Font.title3.weight(.bold) : Font.headline)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    .multilineTextAlignment(.leading)
                if let timing = exam.timing {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(timing.dateText)
                            .font(.subheadline.weight(.semibold))
                        if let clock = timing.clockText {
                            Text(typeSize.isAccessibilitySize ? clock.replacingOccurrences(of: " – ", with: "–") : clock)
                                .font(.subheadline)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if let time = exam.time {
                    AcademicMeta(time, systemImage: "clock")
                } else {
                    Text("时间待定")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
            if typeSize.isAccessibilitySize, exam.timing?.phase(at: now) == .finished {
                Text("已结束").font(.caption)
            }
            if let timing = exam.timing, timing.phase(at: now) != .finished {
                if typeSize.isAccessibilitySize {
                    let countdown = timing.countdown(at: now)
                    Text("\(countdown.value) \(countdown.unit)").rollingValue().font(.headline).foregroundStyle(.tint)
                } else if prominent {
                    let countdown = timing.countdown(at: now)
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(countdown.value).rollingValue()
                            .font(.system(size: countdownSize, weight: .heavy, design: .rounded))
                            .foregroundStyle(.tint)
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                        Text(countdown.unit)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .layoutPriority(1)
                } else {
                    let badge = timing.badge(at: now)
                    AcademicTag(badge.text, tone: badge.tone)
                }
            }
        }
    }
}

/// 票根：校区、考场靠左，座位号像登机牌一样放在最右边
private struct ExamTicketStub: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let exam: ExamEntry
    let prominent: Bool

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        layout {
            if let campus = exam.campus {
                ExamStubField(label: "校区", value: campus, prominent: prominent)
            }
            if let location = exam.location {
                ExamStubField(label: "考场", value: location, prominent: prominent)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if exam.seat != nil && !typeSize.isAccessibilitySize {
                Spacer(minLength: 0)
            }
            if let seat = exam.seat {
                ExamStubField(label: "座位", value: seat, prominent: prominent, isSeat: !typeSize.isAccessibilitySize)
                    .frame(minWidth: 44, alignment: .trailing)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ExamStubField: View {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var typeSize
    let label: LocalizedStringKey
    let value: String
    let prominent: Bool
    var isSeat = false

    var body: some View {
        VStack(alignment: isSeat ? .trailing : .leading, spacing: 3) {
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(prominent ? Color.white.opacity(contrast == .increased ? 1 : 0.75) : Color.secondary)
            Text(value)
                .font(isSeat ? Font.system(.title2, design: .rounded).weight(.heavy) : Font.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(prominent ? Color.white : (isSeat ? Color.accentColor : Color.primary))
                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                .minimumScaleFactor(0.75)
                .multilineTextAlignment(isSeat ? .trailing : .leading)
        }
    }
}

/// 直接从票面和票根的背景路径扣出缺口，换列时无需混合黑色遮罩。
private struct ExamTicketPaper: Shape {
    static let radius: CGFloat = 10
    let perforation: VerticalEdge?

    func path(in rect: CGRect) -> Path {
        guard let perforation else { return Path(rect) }
        let y = perforation == .top ? rect.minY : rect.maxY
        var holes = Path()
        for x in [rect.minX, rect.maxX] {
            holes.addEllipse(in: CGRect(x: x, y: y, width: 0, height: 0)
                .insetBy(dx: -Self.radius, dy: -Self.radius))
        }
        return Path(rect).subtracting(holes)
    }
}

private struct ExamDashedLine: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}

private struct ExamDoneStamp: View {
    var body: some View {
        Text("已考")
            .font(.system(.subheadline, design: .rounded).weight(.heavy))
            .foregroundStyle(Color.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.secondary, lineWidth: 1.5)
            }
            .rotationEffect(.degrees(-12))
            .accessibilityLabel("已结束")
    }
}

// MARK: - 详情

private struct CustomExamDetail: View {
    let store: CustomExamStore
    let id: UUID
    @State private var draft: CustomExam?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let current = store.exam(id: id)
        Group {
            if let current {
                let edit = { draft = current }
                ExamDetail(exam: ExamEntry(current.arrangement, customAction: edit))
                    .toolbar {
                        ToolbarItem(placement: .primaryAction) {
                            Button("编辑", action: edit)
                        }
                    }
            }
        }
        .sheet(item: $draft, onDismiss: {
            if store.exam(id: id) == nil { dismiss() }
        }) { exam in
            CustomExamForm(store: store, draft: exam)
        }
        .onChange(of: current == nil, initial: true) { _, removed in
            guard removed else { return }
            if draft != nil { draft = nil } else { dismiss() }
        }
    }
}

private struct ExamDetail: View {
    let exam: ExamEntry

    var body: some View {
        let room = exam.location.flatMap { TimetableClassroom.code(fromName: $0) == nil ? nil : $0 }
        let fields = exam.fields.filter { room == nil || $0.name != "场地" }
        AcademicDetailPage(title: exam.course, fields: fields) {
            TimelineView(.everyMinute) { context in
                ExamTicketFace(
                    exam: exam,
                    now: context.date,
                    prominent: exam.timing?.phase(at: context.date) != .finished
                )
            }
            if let room { ClassroomLocationRow(location: room) }
        }
    }
}
