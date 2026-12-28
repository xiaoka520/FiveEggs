import SwiftUI
import WUSTFoundation

/// 添加自建课程
///
/// 版式照着课程详情来：课程名当标题，下面依次是时间、教学周、地点、教师，填完的样子就是详情里看到的样子。
/// - 星期、节次、教学周都直接点选，不用一层层打开菜单。节次条点一下选中那一大节，再点同一格只留这一节；
///   节次和教学周都能按住拖动，一次选一串。
/// - 节次条和课表网格一样分组：两节一组，上午、下午、晚上之间留宽缝，下面标出每个大节几点开始。
/// - 和已有课程撞上时，在教学周下面提一句，但不拦着：课表里时间重叠的课会上下平分一格。
struct CustomCourseForm: View {
    private let initialWeek: Int
    private let weekLimit: Int
    private let sectionLimit: Int
    private let campus: TimetableCampus
    private let accent: Color
    private let originalMeeting: CourseMeeting?
    private let initialSections: ClosedRange<Int>
    private let existingMeetings: [CourseMeeting]
    private let close: () -> Void
    private let save: (CourseMeeting) throws -> Void

    /// 填过文字时为 true。课表页点卡片外面要关掉时，靠它决定要不要先确认
    @Binding private var hasUnsavedInput: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var name = ""
    @State private var location = ""
    @State private var teacher = ""
    @State private var teachingClass = ""
    @State private var weekday: Weekday
    @State private var sections: ClosedRange<Int>
    @State private var weeks: Set<Int>
    @State private var saveFailed = false
    @FocusState private var focus: Field?

    @ScaledMetric(relativeTo: .body) private var fieldHeight = CustomCourseForm.baseFieldHeight

    private enum Field: Hashable {
        case name, location, teacher, teachingClass
    }

    #if os(macOS)
    private static let buttonSize: CGFloat = 30
    private static let saveButtonHeight: CGFloat = 30
    private static let baseFieldHeight: CGFloat = 24
    #else
    private static let buttonSize: CGFloat = 44
    private static let saveButtonHeight: CGFloat = 48
    private static let baseFieldHeight: CGFloat = 38
    #endif

    fileprivate static let weekdays: [Weekday] = [
        .monday, .tuesday, .wednesday, .thursday, .friday, .saturday, .sunday,
    ]

    init(
        week: Int, weekCount: Int, weekday: Weekday, sections: ClosedRange<Int>,
        campus: TimetableCampus, accent: Color, existingMeetings: [CourseMeeting] = [],
        originalMeeting: CourseMeeting? = nil,
        hasUnsavedInput: Binding<Bool> = .constant(false),
        close: @escaping () -> Void, save: @escaping (CourseMeeting) throws -> Void
    ) {
        // 知道学期有几周就只列到最后一周（课表也只能翻到那一周）；不知道时和以前一样列到第 30 周
        let weekLimit = weekCount > 0 ? max(weekCount, week) : max(week, 30)
        let sectionLimit = max(12, sections.upperBound)
        let first = min(max(sections.lowerBound, 1), sectionLimit)
        let last = min(max(sections.upperBound, first), sectionLimit)
        let initialWeek = min(max(week, 1), weekLimit)

        self.initialWeek = initialWeek
        self.weekLimit = weekLimit
        self.sectionLimit = sectionLimit
        self.campus = campus
        self.accent = accent
        self.originalMeeting = originalMeeting
        self.initialSections = first...last
        self.existingMeetings = existingMeetings
        _name = State(initialValue: originalMeeting?.name ?? "")
        _location = State(initialValue: originalMeeting?.location ?? "")
        _teacher = State(initialValue: originalMeeting?.teacher ?? "")
        _teachingClass = State(initialValue: originalMeeting?.teachingClass ?? "")
        self.close = close
        self.save = save
        _hasUnsavedInput = hasUnsavedInput
        _weekday = State(initialValue: weekday)
        _sections = State(initialValue: first...last)
        _weeks = State(initialValue: originalMeeting.map { Set($0.weeks) } ?? [initialWeek])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            Divider()
            timeSection
            weekSection
            Divider()
            detailFields
            saveButton
        }
        .tint(accent)
        #if !os(visionOS)
        .sensoryFeedback(.selection, trigger: weekday)
        .sensoryFeedback(.selection, trigger: sections)
        .sensoryFeedback(.selection, trigger: weeks)
        #endif
        .onChange(of: hasText) { _, value in
            hasUnsavedInput = value
        }
        .onDisappear { hasUnsavedInput = false }
        .alert("无法保存课程", isPresented: $saveFailed) {
            Button("好", role: .cancel) {}
        }
    }

    // MARK: - 课程名

    private var header: some View {
        HStack(spacing: 10) {
            TextField("课程名称", text: $name, axis: dynamicTypeSize.isAccessibilitySize ? .vertical : .horizontal)
                .textFieldStyle(.plain)
                .font(.title2.bold())
                .focused($focus, equals: .name)
                // 名字填完先收起键盘，下面的时间和教学周才露得出来
                .submitLabel(.done)
                .onSubmit { focus = nil }

            Button("关闭", systemImage: "xmark", action: close)
                .labelStyle(.iconOnly)
                .font(dynamicTypeSize.isAccessibilitySize ? .system(size: 18, weight: .semibold) : .body)
                .buttonStyle(.plain)
                .foregroundStyle(accent)
                .frame(width: Self.buttonSize, height: Self.buttonSize)
                .contentShape(Rectangle())
                // 按 Esc 关掉
                .keyboardShortcut(.cancelAction)
        }
    }

    // MARK: - 时间

    private var timeSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if dynamicTypeSize.isAccessibilitySize {
                Text(timeText)
                    .font(.headline.monospacedDigit())
                    .accessibilityLabel("时间，\(timeText)")
                selectionRow("星期", value: weekdayTitle) {
                    ForEach(Self.weekdays, id: \.self) { day in
                        Button(TimetableWeekGrid.weekdayTitles[day.rawValue - 1]) { weekday = day }
                    }
                }
                selectionRow("开始节次", value: String(localized: "第 \(sections.lowerBound) 节")) {
                    ForEach(1...sectionLimit, id: \.self) { start in
                        Button("第 \(start) 节") { sections = start...max(start, sections.upperBound) }
                    }
                }
                selectionRow("结束节次", value: String(localized: "第 \(sections.upperBound) 节")) {
                    ForEach(sections.lowerBound...sectionLimit, id: \.self) { end in
                        Button("第 \(end) 节") { sections = sections.lowerBound...end }
                    }
                }
            } else {
                LabeledContent {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("\(weekdayTitle) 第 \(Self.rangeText(Array(sections))) 节")
                        Text(timeText)
                            .foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.trailing)
                } label: {
                    Label("时间", systemImage: "clock")
                }

                Group {
                    WeekdayPicker(selection: $weekday, accent: accent, onInteract: endEditing)
                    SectionRuler(
                        selection: $sections,
                        limit: sectionLimit,
                        campus: campus,
                        accent: accent,
                        spokenValue: String(localized: "第 \(Self.rangeText(Array(sections))) 节，\(timeText)"),
                        onInteract: endEditing
                    )
                }
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            }
        }
    }

    private func selectionRow<Content: View>(_ title: LocalizedStringKey, value: String,
                                             @ViewBuilder options: () -> Content) -> some View {
        let label = Text(title).font(.subheadline).foregroundStyle(.secondary)
        let selection = HStack(spacing: 6) {
            Text(value)
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 16, weight: .semibold))
        }
        .foregroundStyle(accent)

        return Menu {
            options()
        } label: {
            ViewThatFits(in: .horizontal) {
                HStack {
                    label.fixedSize()
                    Spacer(minLength: 8)
                    selection.fixedSize()
                }
                VStack(alignment: .leading, spacing: 2) {
                    label
                    selection
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .accessibilityInputLabels([Text(title)])
    }

    // MARK: - 教学周

    private var weekSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if dynamicTypeSize.isAccessibilitySize {
                Text("教学周").font(.headline).accessibilityAddTraits(.isHeader)
                weekMenu
                    .frame(minHeight: 44)
            } else {
                LabeledContent {
                    weekMenu
                } label: {
                    Label("教学周", systemImage: "calendar")
                }
            }

            if dynamicTypeSize.isAccessibilitySize {
                WeekPicker(selection: $weeks, limit: weekLimit, markedWeek: initialWeek,
                           accent: accent, onInteract: endEditing)
                if let warning = weeks.isEmpty ? String(localized: "至少选择一周") : conflictText {
                    Label(warning, systemImage: "exclamationmark.circle").font(.footnote)
                }
            } else {
                Group {
                    WeekPicker(
                        selection: $weeks,
                        limit: weekLimit,
                        markedWeek: initialWeek,
                        accent: accent,
                        onInteract: endEditing
                    )
                    note
                }
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            }
        }
    }

    /// 常用的几种周次一下选好；零散的周还是在下面的格子里点
    private var weekMenu: some View {
        Menu {
            Button("仅第 \(initialWeek) 周") { applyWeeks([initialWeek]) }
            if initialWeek < weekLimit {
                Button("从第 \(initialWeek) 周起") { applyWeeks(Set(initialWeek...weekLimit)) }
            }
            Divider()
            Button("每周") { applyWeeks(Set(1...weekLimit)) }
            Button("单周") { applyWeeks(Set(stride(from: 1, through: weekLimit, by: 2))) }
            Button("双周") { applyWeeks(Set(stride(from: 2, through: weekLimit, by: 2))) }
        } label: {
            HStack(spacing: 4) {
                Text(weekSummary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 1 : 0.8)
                    .multilineTextAlignment(.leading)
                Image(systemName: "chevron.up.chevron.down")
                    .font(dynamicTypeSize.isAccessibilitySize ? .system(size: 16, weight: .semibold) : .caption2.weight(.semibold))
            }
            .foregroundStyle(accent)
            .contentShape(Rectangle())
        }
        #if os(macOS)
        // 和学期菜单一样：只显示自己画的文字和箭头，不要系统弹出按钮的外框
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        #endif
        .accessibilityLabel("教学周")
        .accessibilityValue(weekSummary)
        .accessibilityHint("快速选择每周、单周或双周")
    }

    /// 教学周下面固定占一行：平时提示可以拖动，没选周或者撞课时换成提醒。
    /// 行数不变，拖动途中卡片不会因为多出一行重新居中、在手指底下挪位置
    private var note: some View {
        let warning = weeks.isEmpty ? String(localized: "至少选择一周") : conflictText

        return Label {
            Text(warning ?? String(localized: "按住拖动可连续选择多节或多周"))
        } icon: {
            Image(systemName: warning == nil ? "hand.draw" : "exclamationmark.circle")
                .foregroundStyle(warning == nil ? Color.secondary : Color.orange)
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    // MARK: - 课程补充信息

    @ViewBuilder
    private var detailFields: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                fieldLabel("地点或教室编号", systemImage: "mappin.and.ellipse")
                textField("地点", text: $location, field: .location, next: .teacher)
                fieldLabel("教师", systemImage: "person")
                    .padding(.top, 6)
                textField("教师", text: $teacher, field: .teacher, next: .teachingClass)
                fieldLabel("教学班", systemImage: "person.3")
                    .padding(.top, 6)
                textField("教学班", text: $teachingClass, field: .teachingClass, next: nil)
            }
        } else {
            // 用网格让输入框左边对齐
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    fieldLabel("地点", systemImage: "mappin.and.ellipse")
                    textField("地点", text: $location, field: .location, next: .teacher)
                }
                GridRow {
                    fieldLabel("教师", systemImage: "person")
                    textField("教师", text: $teacher, field: .teacher, next: .teachingClass)
                }
                GridRow {
                    fieldLabel("教学班", systemImage: "person.3")
                    textField("教学班", text: $teachingClass, field: .teachingClass, next: nil)
                }
            }
        }
    }

    /// 输入框自己带着同样的无障碍名称，旁白不用再把左边的标签读一遍
    @ViewBuilder private func fieldLabel(_ title: LocalizedStringKey, systemImage: String) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            Text(title).font(.headline).accessibilityHidden(true)
        } else {
            Label(title, systemImage: systemImage).accessibilityHidden(true)
        }
    }

    private func textField(
        _ title: LocalizedStringKey, text: Binding<String>, field: Field, next: Field?
    ) -> some View {
        let placeholder: LocalizedStringKey = field == .location && !dynamicTypeSize.isAccessibilitySize ? "地点或教室编号" : "选填"
        return TextField(placeholder, text: text, axis: dynamicTypeSize.isAccessibilitySize ? .vertical : .horizontal)
            .textFieldStyle(.plain)
            .focused($focus, equals: field)
            .submitLabel(next == nil ? .done : .next)
            .onSubmit { focus = next }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: fieldHeight)
            .background(emptyFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityLabel(title)
    }

    // MARK: - 保存

    private var saveButton: some View {
        Button(action: saveCourse) {
            Text(originalMeeting == nil ? LocalizedStringKey("添加课程") : LocalizedStringKey("保存修改"))
                .font(.body.weight(.semibold))
                .foregroundStyle(canSave ? onAccent : Color.secondary)
                .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 10 : 0)
                .frame(maxWidth: .infinity, minHeight: Self.saveButtonHeight)
                .background(canSave ? accent : emptyFill, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(CardPressStyle())
        .disabled(!canSave)
        .keyboardShortcut(.return, modifiers: .command)
    }

    private var canSave: Bool {
        !Self.clean(name).isEmpty && !weeks.isEmpty
    }

    private var hasText: Bool {
        [name, location, teacher, teachingClass].contains { !Self.clean($0).isEmpty }
    }

    private func saveCourse() {
        let title = Self.clean(name)
        guard !title.isEmpty, !weeks.isEmpty else { return }
        let place = resolvedLocation
        let person = Self.clean(teacher)
        let className = Self.clean(teachingClass)

        let meeting = CourseMeeting(
            name: title,
            weekday: weekday,
            weeks: weeks.sorted(),
            sections: sections == initialSections ? originalMeeting?.sections ?? Array(sections) : Array(sections),
            courseID: originalMeeting == nil ? "custom:" + UUID().uuidString : originalMeeting?.courseID,
            teacher: person.isEmpty ? nil : person,
            teachingClass: className.isEmpty ? nil : className,
            location: place
        )
        do {
            try save(meeting)
            AppDebug.log("customCourse.saved")
            hasUnsavedInput = false
            close()
        } catch {
            saveFailed = true
            AppDebug.log("customCourse.failed type=\(type(of: error))")
        }
    }

    // MARK: - 文字

    private var weekdayTitle: String {
        Self.weekdays.firstIndex(of: weekday).map { TimetableWeekGrid.weekdayTitles[$0] } ?? ""
    }

    private var resolvedLocation: String? {
        TimetableClassroom.resolvedName(location)
    }

    /// 按填的地点取作息：有的教学楼上课时间和别处不一样
    private var timeText: String {
        campus.classTime(sections: sections, location: resolvedLocation)
            .map(TimetableCampus.timeLabel) ?? String(localized: "时间待定")
    }

    /// 教学周的简短说明：单双周直接说出来，零散的周列出来，太碎了只说一共几周
    private var weekSummary: String {
        let sorted = weeks.sorted()
        guard let first = sorted.first, let last = sorted.last else { return String(localized: "未选择") }

        if sorted.count >= 3, sorted.count == (last - first) / 2 + 1,
           sorted.allSatisfy({ ($0 - first).isMultiple(of: 2) }) {
            return first.isMultiple(of: 2)
                ? String(localized: "第 \(first)–\(last) 周（双周）")
                : String(localized: "第 \(first)–\(last) 周（单周）")
        }
        if TimetableWeekGrid.runs(sorted).count <= 3 {
            return String(localized: "第 \(Self.rangeText(sorted)) 周")
        }
        return String(localized: "共 \(sorted.count) 周")
    }

    /// 同一天、节次有交叉、教学周也有交叉，才算撞课
    private var conflictText: String? {
        var overlaps: [String: Set<Int>] = [:]
        for meeting in existingMeetings where meeting.weekday == weekday {
            guard meeting.sections.contains(where: { sections.contains($0) }) else { continue }
            let shared = weeks.intersection(meeting.weeks)
            if !shared.isEmpty {
                overlaps[meeting.name, default: []].formUnion(shared)
            }
        }

        let names = overlaps.keys.sorted()
        guard let only = names.first else { return nil }

        if names.count == 1, let shared = overlaps[only], shared.count < weeks.count {
            return String(localized: "第 \(Self.rangeText(shared.sorted())) 周与「\(only)」时间重叠")
        }
        let listed = names.prefix(2).map { "「\($0)」" }.joined()
        return names.count > 2
            ? String(localized: "与\(listed)等 \(names.count) 门课时间重叠")
            : String(localized: "与\(listed)时间重叠")
    }

    /// [1, 2, 3, 5] → “1–3、5”，和课程详情里的写法一样
    private static func rangeText(_ numbers: [Int]) -> String {
        TimetableWeekGrid.runs(numbers)
            .map { $0.lowerBound == $0.upperBound ? "\($0.lowerBound)" : "\($0.lowerBound)–\($0.upperBound)" }
            .joined(separator: "、")
    }

    private static func clean(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - 小工具

    private var onAccent: Color {
        Chip.onAccent(colorScheme)
    }

    private var emptyFill: Color {
        TimetableWeekGrid.emptyCellFill(colorScheme)
    }

    /// 点了星期、节次、教学周就收起键盘。放在松手之后：按下去就收的话，
    /// 卡片会跟着键盘一起变高、挪位置，手指底下的格子就不是刚才按的那一格了
    private func endEditing() {
        focus = nil
    }

    private func applyWeeks(_ next: Set<Int>) {
        focus = nil
        withAnimation(reduceMotion ? nil : Chip.animation) {
            weeks = next
        }
    }
}

// MARK: - 星期

private extension CustomCourseForm {
    struct WeekdayPicker: View {
        @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
        @Binding var selection: Weekday
        let accent: Color
        let onInteract: () -> Void

        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @ScaledMetric(relativeTo: .footnote) private var chipHeight = Chip.baseHeight

        var body: some View {
            HStack(spacing: Chip.gap) {
                ForEach(CustomCourseForm.weekdays.indices, id: \.self) { index in
                    let day = CustomCourseForm.weekdays[index]
                    let isSelected = day == selection

                    Button {
                        withAnimation(reduceMotion ? nil : Chip.animation) {
                            selection = day
                        }
                        onInteract()
                    } label: {
                        Text(TimetableWeekGrid.weekdayTitles[index])
                            .underline(differentiate && isSelected)
                            .font(.footnote.weight(isSelected ? .semibold : .regular))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .foregroundStyle(isSelected ? Chip.onAccent(colorScheme) : Color.primary)
                            .frame(maxWidth: .infinity, minHeight: chipHeight)
                            .background(
                                isSelected ? accent : TimetableWeekGrid.emptyCellFill(colorScheme),
                                in: Chip.shape
                            )
                            .contentShape(Chip.shape)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("星期")
        }
    }
}

// MARK: - 节次

private extension CustomCourseForm {
    /// 一排节次格子。点一下选中那一大节，再点同一格只留这一节；按住拖动，从起点到手指下面这一段都选上
    struct SectionRuler: View {
        @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
        @Binding var selection: ClosedRange<Int>
        let limit: Int
        let campus: TimetableCampus
        let accent: Color
        /// 旁白读出来的当前选择，含具体时间
        let spokenValue: String
        let onInteract: () -> Void

        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @ScaledMetric(relativeTo: .footnote) private var chipHeight = Chip.baseHeight
        @ScaledMetric(relativeTo: .caption2) private var labelHeight: CGFloat = 14

        /// 这一下从哪按下去的、手指离开过起点那一格没有。没离开过就算点按，松手时再处理
        @State private var dragStart: CGPoint?
        @State private var dragMoved = false

        var body: some View {
            let height = chipHeight + 4 + labelHeight
            let fill = TimetableWeekGrid.emptyCellFill(colorScheme)

            GeometryReader { proxy in
                let frames = Self.frames(count: limit, width: proxy.size.width)
                let first = frames[selection.lowerBound - 1]
                let last = frames[selection.upperBound - 1]

                ZStack(alignment: .topLeading) {
                    ForEach(frames.indices, id: \.self) { index in
                        Chip.shape
                            .fill(fill)
                            .frame(width: frames[index].width, height: chipHeight)
                            .placed(at: CGPoint(x: frames[index].minX, y: 0))
                    }

                    // 两层数字使用同一套字形和坐标。仅移动高亮层的遮罩，让底色和字色始终同步。
                    numbers(frames, highlighted: false)
                        .frame(width: proxy.size.width, height: chipHeight, alignment: .topLeading)
                        .overlay {
                            numbers(frames, highlighted: true)
                                .frame(width: proxy.size.width, height: chipHeight, alignment: .topLeading)
                                .background(accent)
                                .mask(alignment: .leading) {
                                    Chip.shape
                                        .frame(width: last.maxX - first.minX, height: chipHeight)
                                        .offset(x: first.minX)
                                        .animation(reduceMotion || dragMoved ? nil : Chip.animation, value: selection)
                                }
                                .accessibilityHidden(true)
                        }

                    // 每个大节下面标开始时间，和课表左边的时间列对得上
                    ForEach(Self.pairs(upTo: limit), id: \.lowerBound) { pair in
                        if let start = startTime(of: pair) {
                            let isSelected = pair.overlaps(selection)
                            Text(start)
                                .font(.caption2.weight(.medium))
                                .monospacedDigit()
                                .foregroundStyle(isSelected ? accent : Color.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                                .frame(width: frames[pair.upperBound - 1].maxX - frames[pair.lowerBound - 1].minX)
                                .placed(at: CGPoint(x: frames[pair.lowerBound - 1].minX, y: chipHeight + 4))
                        }
                    }
                }
                .frame(width: proxy.size.width, height: height, alignment: .topLeading)
                .contentShape(Rectangle())
                .gesture(dragGesture(frames: frames))
            }
            .frame(height: height)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("节次")
            .accessibilityValue(spokenValue)
            .accessibilityHint("向上或向下轻扫，整体往后或往前移")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: shift(forward: true)
                case .decrement: shift(forward: false)
                @unknown default: break
                }
            }
            .accessibilityAction(named: "多选一节") { resize(by: 1) }
            .accessibilityAction(named: "少选一节") { resize(by: -1) }
        }

        private func numbers(_ frames: [Span], highlighted: Bool) -> some View {
            ZStack(alignment: .topLeading) {
                ForEach(frames.indices, id: \.self) { index in
                    Text(index + 1, format: .number)
                        .underline(differentiate && highlighted)
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(highlighted ? Chip.onAccent(colorScheme) : Color.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .frame(width: frames[index].width, height: chipHeight)
                        .placed(at: CGPoint(x: frames[index].minX, y: 0))
                }
            }
        }

        private func dragGesture(frames: [Span]) -> some Gesture {
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    // 起点变了就是新的一下。手势被系统打断时不会走 onEnded，靠这个把上一次的状态清掉
                    if dragStart != value.startLocation {
                        dragStart = value.startLocation
                        dragMoved = false
                    }
                    let anchor = Self.cell(at: value.startLocation.x, in: frames) + 1
                    let current = Self.cell(at: value.location.x, in: frames) + 1
                    if current != anchor { dragMoved = true }
                    guard dragMoved else { return }

                    let next = min(anchor, current)...max(anchor, current)
                    if next != selection { selection = next }
                }
                .onEnded { value in
                    if !dragMoved {
                        tap(Self.cell(at: value.startLocation.x, in: frames) + 1)
                    }
                    dragStart = nil
                    dragMoved = false
                    onInteract()
                }
        }

        /// 课大多两节连上，点一下就选那一大节；已经正好是这一大节时再点，只留点的这一节
        private func tap(_ period: Int) {
            let first = period.isMultiple(of: 2) ? period - 1 : period
            let pair = first...min(first + 1, limit)
            selection = selection == pair ? period...period : pair
        }

        /// 旁白里上下轻扫：正好一个大节时按大节移，否则一节一节移，长度不变
        private func shift(forward: Bool) {
            let isPair = selection.count == 2 && !selection.lowerBound.isMultiple(of: 2)
            let step = (isPair ? 2 : 1) * (forward ? 1 : -1)
            let length = selection.count
            let lower = min(max(selection.lowerBound + step, 1), limit - length + 1)
            selection = lower...(lower + length - 1)
        }

        private func resize(by delta: Int) {
            let upper = min(max(selection.upperBound + delta, selection.lowerBound), limit)
            selection = selection.lowerBound...upper
        }

        /// timeLabel 形如 “08:20–10:00”，取前一半
        private func startTime(of pair: ClosedRange<Int>) -> String? {
            guard let time = campus.classTime(sections: pair, location: nil) else { return nil }
            return TimetableCampus.timeLabel(time)
                .split(whereSeparator: { "–—-~～至".contains($0) })
                .first
                .map { $0.trimmingCharacters(in: .whitespaces) }
        }

        private static func pairs(upTo limit: Int) -> [ClosedRange<Int>] {
            stride(from: 1, through: limit, by: 2).map { $0...min($0 + 1, limit) }
        }

        /// 每一节在节次条上的横向范围。同一大节的两节挨着，大节之间稍宽，
        /// 上午、下午、晚上之间最宽，和课表网格分段的位置一样
        private static func frames(count: Int, width: CGFloat) -> [Span] {
            guard count > 0 else { return [] }
            let breaks = Set(TimetableWeekGrid.sessionBreakRows.map { $0 * 2 + 2 })
            let gaps = (1..<count).map { period -> CGFloat in
                if breaks.contains(period) { return 10 }
                return period.isMultiple(of: 2) ? 5 : 2
            }
            let cell = max(0, (width - gaps.reduce(0, +)) / CGFloat(count))

            var frames: [Span] = []
            var x: CGFloat = 0
            for index in 0..<count {
                frames.append(Span(minX: x, maxX: x + cell))
                if index < gaps.count { x += cell + gaps[index] }
            }
            return frames
        }

        /// 手指下面是第几格（从 0 开始）。落在缝里的算离得近的那一格，拖出两头时贴着两头
        private static func cell(at x: CGFloat, in frames: [Span]) -> Int {
            guard let first = frames.first, let last = frames.last else { return 0 }
            if x <= first.maxX { return 0 }
            if x >= last.minX { return frames.count - 1 }
            for index in 1..<frames.count where x < frames[index].minX {
                let previous = frames[index - 1]
                if x <= previous.maxX { return index - 1 }
                return x - previous.maxX < frames[index].minX - x ? index - 1 : index
            }
            return frames.count - 1
        }
    }
}

// MARK: - 教学周

private extension CustomCourseForm {
    /// 教学周格子。点一下切换一周；按住拖动，从起点到手指下面这一段一起选上或一起取消，
    /// 看起点那一周原来选没选
    struct WeekPicker: View {
        @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
        @Binding var selection: Set<Int>
        let limit: Int
        /// 打开表单时正在看的那一周，格子底下点一个小圆点
        let markedWeek: Int
        let accent: Color
        let onInteract: () -> Void

        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.dynamicTypeSize) private var typeSize
        @ScaledMetric(relativeTo: .footnote) private var scaledHeight = Chip.baseHeight
        @ScaledMetric(relativeTo: .caption) private var numberSize: CGFloat = 12
        @State private var availableWidth: CGFloat = 0

        private var chipHeight: CGFloat {
            typeSize.isAccessibilitySize ? max(48, numberSize * 1.3 + 20) : scaledHeight
        }

        private var columnCount: Int {
            guard typeSize.isAccessibilitySize else { return Self.columns(for: limit) }
            let preferred = typeSize >= .accessibility4 ? 3 : (typeSize >= .accessibility2 ? 4 : 5)
            let minimumWidth = max(44, numberSize * 1.4 + 12)
            let fitting = Int((availableWidth + Chip.gap) / (minimumWidth + Chip.gap))
            return min(limit, preferred, availableWidth > 0 ? max(1, fitting) : preferred)
        }
        @State private var drag: Drag?

        private struct Drag {
            let start: CGPoint
            let anchor: Int
            let selects: Bool
            /// 按下去之前选了哪些周。拖回来时按它恢复，不会越拖越乱
            let baseline: Set<Int>
        }

        var body: some View {
            let columns = columnCount
            let rows = (limit + columns - 1) / columns
            let height = CGFloat(rows) * chipHeight + CGFloat(rows - 1) * Chip.gap
            let fill = TimetableWeekGrid.emptyCellFill(colorScheme)

            GeometryReader { proxy in
                let geometry = Geometry(count: limit, columns: columns, width: proxy.size.width, chipHeight: chipHeight)

                ZStack(alignment: .topLeading) {
                    ForEach(1...limit, id: \.self) { week in
                        Chip.shape
                            .fill(fill)
                            .frame(width: geometry.chipWidth, height: chipHeight)
                            .placed(at: geometry.origin(of: week))
                    }

                    // 连着选中的几周连成一条，换行处断开
                    ForEach(bands(columns: columns), id: \.lowerBound) { band in
                        let start = geometry.origin(of: band.lowerBound)
                        let end = geometry.origin(of: band.upperBound)
                        Chip.shape
                            .fill(accent)
                            .frame(width: end.x + geometry.chipWidth - start.x, height: chipHeight)
                            .placed(at: start)
                    }

                    ForEach(1...limit, id: \.self) { week in
                        label(for: week, geometry: geometry)
                    }
                }
                .frame(width: proxy.size.width, height: height, alignment: .topLeading)
                .contentShape(Rectangle())
                .gesture(dragGesture(geometry), isEnabled: !typeSize.isAccessibilitySize)
                // A tall grid must still let a vertical swipe scroll the form.
                .gesture(LongPressGesture(minimumDuration: 0.3)
                    .sequenced(before: dragGesture(geometry)), isEnabled: typeSize.isAccessibilitySize)
                .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                    guard drag == nil else { return }
                    let week = geometry.week(at: tap.location)
                    let origin = geometry.origin(of: week)
                    guard tap.location.x < origin.x + geometry.chipWidth + Chip.gap else { return }
                    toggle(week)
                    onInteract()
                }, isEnabled: typeSize.isAccessibilitySize)
            }
            .frame(height: height)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("教学周")
        }

        private func label(for week: Int, geometry: Geometry) -> some View {
            let isSelected = selection.contains(week)
            let onAccent = Chip.onAccent(colorScheme)

            return Text(week, format: .number)
                .font(.caption.weight(isSelected ? .semibold : .regular))
                .monospacedDigit()
                .foregroundStyle(isSelected ? onAccent : Color.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(width: geometry.chipWidth, height: chipHeight)
                .overlay(alignment: .topTrailing) {
                    if (typeSize.isAccessibilitySize || differentiate) && isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: typeSize.isAccessibilitySize ? 11 : 8, weight: .bold))
                            .foregroundStyle(onAccent)
                            .padding(typeSize.isAccessibilitySize ? 4 : 2)
                            .accessibilityHidden(true)
                    }
                }
                .overlay(alignment: .bottom) {
                    if week == markedWeek {
                        Circle()
                            .fill(isSelected ? onAccent : accent)
                            .frame(width: 4, height: 4)
                            .padding(.bottom, 3)
                    }
                }
                .placed(at: geometry.origin(of: week))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(week == markedWeek ? Text("第 \(week) 周，正在查看") : Text("第 \(week) 周"))
                .accessibilityInputLabels([Text("第 \(week) 周"), Text("\(week) 周")])
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { toggle(week) }
        }

        private func dragGesture(_ geometry: Geometry) -> some Gesture {
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    // 起点变了就是新的一下。手势被系统打断时不会走 onEnded，靠这个丢掉上一次的状态
                    if drag?.start != value.startLocation {
                        let anchor = geometry.week(at: value.startLocation)
                        drag = Drag(
                            start: value.startLocation,
                            anchor: anchor,
                            selects: !selection.contains(anchor),
                            baseline: selection
                        )
                    }
                    guard let active = drag else { return }

                    let current = geometry.week(at: value.location)
                    let range = min(active.anchor, current)...max(active.anchor, current)
                    let next = active.selects
                        ? active.baseline.union(range)
                        : active.baseline.subtracting(range)
                    if next != selection { selection = next }
                }
                .onEnded { _ in
                    drag = nil
                    onInteract()
                }
        }

        private func toggle(_ week: Int) {
            if selection.contains(week) {
                selection.remove(week)
            } else {
                selection.insert(week)
            }
        }

        /// 选中的周先按连续段切开，再在换行处切开，每一段画成一条
        private func bands(columns: Int) -> [ClosedRange<Int>] {
            let weeks = selection.filter { (1...limit).contains($0) }.sorted()
            if typeSize.isAccessibilitySize { return weeks.map { $0...$0 } }
            return TimetableWeekGrid.runs(weeks).flatMap { run -> [ClosedRange<Int>] in
                var pieces: [ClosedRange<Int>] = []
                var start = run.lowerBound
                while start <= run.upperBound {
                    let rowEnd = ((start - 1) / columns + 1) * columns
                    let end = min(run.upperBound, rowEnd)
                    pieces.append(start...end)
                    start = end + 1
                }
                return pieces
            }
        }

        /// 一行最多 11 周，各行尽量一样长：22 周排成 11 + 11，30 周排成 10 + 10 + 10
        private static func columns(for count: Int) -> Int {
            let rows = max(1, (count + 10) / 11)
            return max(1, (count + rows - 1) / rows)
        }

        struct Geometry {
            let count: Int
            let columns: Int
            let chipWidth: CGFloat
            let chipHeight: CGFloat

            init(count: Int, columns: Int, width: CGFloat, chipHeight: CGFloat) {
                self.count = count
                self.columns = columns
                self.chipWidth = max(0, (width - CGFloat(columns - 1) * Chip.gap) / CGFloat(columns))
                self.chipHeight = chipHeight
            }

            func origin(of week: Int) -> CGPoint {
                let index = week - 1
                return CGPoint(
                    x: CGFloat(index % columns) * (chipWidth + Chip.gap),
                    y: CGFloat(index / columns) * (chipHeight + Chip.gap)
                )
            }

            /// 手指下面是第几周。落在缝里的算离得近的那一格，拖出网格时贴着边上那一格
            func week(at point: CGPoint) -> Int {
                let rows = (count + columns - 1) / columns
                let column = Self.slot(of: point.x, step: chipWidth + Chip.gap, count: columns)
                let row = Self.slot(of: point.y, step: chipHeight + Chip.gap, count: rows)
                return min(row * columns + column + 1, count)
            }

            private static func slot(of position: CGFloat, step: CGFloat, count: Int) -> Int {
                guard step > 0, position.isFinite else { return 0 }
                let slot = ((position + Chip.gap / 2) / step).rounded(.down)
                return Int(min(max(slot, 0), CGFloat(count - 1)))
            }
        }
    }
}

// MARK: - 共用

private extension CustomCourseForm {
    /// 星期、节次、教学周三排小格子共用的尺寸和颜色
    enum Chip {
        #if os(macOS)
        static let baseHeight: CGFloat = 24
        #else
        static let baseHeight: CGFloat = 34
        #endif
        static let gap: CGFloat = 4

        static var shape: RoundedRectangle {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
        }

        static var animation: Animation {
            .snappy(duration: 0.25)
        }

        static func onAccent(_ scheme: ColorScheme) -> Color {
            scheme == .dark ? .black : .white
        }
    }

    struct Span {
        var minX: CGFloat
        var maxX: CGFloat
        var width: CGFloat { maxX - minX }
    }
}

fileprivate extension View {
    /// 放到左上对齐的 ZStack 里的指定位置。用对齐参考线而不用 offset：
    /// 无障碍焦点框和点按范围跟着走，选中的那一条伸缩时也是位置和宽度一起插值
    func placed(at point: CGPoint) -> some View {
        alignmentGuide(.leading) { _ in -point.x }
            .alignmentGuide(.top) { _ in -point.y }
    }
}

#if DEBUG
#Preview("添加课程") {
    @Previewable @State var hasInput = false
    let existing = [
        CourseMeeting(name: String(localized: "线性代数"), weekday: .wednesday, weeks: Array(1...16), sections: [3, 4], location: String(localized: "教四楼 206")),
        // 改成“每周”能看到撞课提醒只列出撞上的那几周
        CourseMeeting(name: String(localized: "形势与政策"), weekday: .wednesday, weeks: [2, 4, 6, 8], sections: [5, 6], location: String(localized: "教三楼 106")),
    ]

    ScrollView {
        CustomCourseForm(
            week: 13, weekCount: 22, weekday: .wednesday, sections: 5...6,
            campus: .huangjiahu, accent: AppPalette.single.accent(in: .light),
            existingMeetings: existing, hasUnsavedInput: $hasInput,
            close: {}, save: { _ in }
        )
        .padding(20)
    }
    .frame(maxWidth: 440)
}
#endif
