import SwiftUI
import OSLog
import WUSTFoundation
#if os(iOS)
import UIKit
#endif

struct TimetableView: View {
    @Environment(\.colorSchemeContrast) private var contrast
    let model: TimetableModel
    let onSignOut: () -> Void
    var learningCampus: CampusSession? = nil
    var companion: () -> CompanionDataSource? = { nil }
    var openTool: (CampusTool) -> Void = { _ in }
    @Environment(ReviewDemoState.self) private var review: ReviewDemoState?
    @State private var fitsInspector = false
    @State private var hidesAgenda = false
    private var showsInspector: Bool { fitsInspector && !hidesAgenda }

    @AppStorage(TimetableWeekGrid.showOtherWeeksKey) private var showOtherWeeks = false
    @AppStorage(TimetableCampus.storageKey) private var campus = TimetableCampus.huangjiahu
    @Environment(\.appPalette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var chosenDay: Weekday?

    @State private var refreshTask: Task<Void, Never>?
    @State private var selectedMeeting: CourseMeeting?
    @State private var courseFormSlot: CourseFormSlot?

    private struct CourseFormSlot {
        let termID: String
        let week: Int
        let weekday: Weekday
        let sections: ClosedRange<Int>
        var original: CourseMeeting? = nil
    }

    private var showsCoursePanel: Bool { (selectedMeeting != nil && !showsInspector) || courseFormSlot != nil }
    @State private var courseRemovalFailed = false
    @State private var isWeekStripVisible = false
    @State private var showsWeekPicker = false
    /// 正在竖着拖的距离（往下为正，按整页坐标量）。拖动时缩略图跟着手指展开、收起，页面本身不动
    @State private var stripDrag: CGFloat = 0
    private enum TimetableDrag {
        case weekStrip, switchWeek, ignored
    }

    /// 根据起手方向锁定操作，拖动中途转向也不会换成另一个操作。
    @State private var timetableDrag: TimetableDrag?
    /// 已经拖过“松手就切换”的位置。拖到这里轻震一下，告诉你可以松手了
    @State private var stripArmed = false
    /// 手势还在进行。手势被系统打断（来电、布局变化）时不会走 onEnded，靠它把拉到一半的缩略图弹回原位
    @GestureState private var isDraggingStrip = false
    /// 缩略图完全展开时的高度（含上方间距），第一次布局时量出来
    @State private var stripHeight: CGFloat = 104
    /// 拖过切换位置、甩开或甩回时轻震一下
    @State private var stripFeedback = 0
    /// 横屏、超大字号这类一屏放不下的情况，才允许上下滚动
    @State private var pageOverflows = false

    #if os(macOS)
    private static let topPadding: CGFloat = 14
    #else
    private static let topPadding: CGFloat = 6
    #endif
    private static let bottomPadding: CGFloat = 10
    private static let pageMargin: CGFloat = 10
    #if os(macOS)
    private static let buttonSize: CGFloat = 36
    private static let compactButtonHeight: CGFloat = 30
    private static let arrowWidth: CGFloat = 38
    #else
    private static let buttonSize: CGFloat = 44
    private static let compactButtonHeight = buttonSize
    private static let arrowWidth: CGFloat = 44
    #endif
    /// 换周：课程卡片淡出、浮现
    private static let weekAnimation = Animation.smooth(duration: 0.45)
    /// 展开、收起每周缩略图
    private static let stripAnimation = Animation.spring(duration: 0.42, bounce: 0.16)

    var body: some View {
        ZStack {
            #if os(macOS)
            adaptiveTimetable
            #elseif os(iOS)
            if UIDevice.current.userInterfaceIdiom == .pad {
                adaptiveTimetable
            } else {
                timetablePage
            }
            #else
            timetablePage
            #endif

            if let meeting = selectedMeeting, !showsInspector {
                coursePanel(close: { selectedMeeting = nil }) {
                    courseDetails(meeting).modifier(AccessibleDetailLayout())
                }
            } else if let slot = courseFormSlot {
                coursePanel(close: { courseFormSlot = nil }) {
                    VStack(alignment: .leading, spacing: 12) {
                        CustomCourseForm(
                            week: slot.week,
                            weekCount: model.weekCount,
                            weekday: slot.weekday,
                            sections: slot.sections,
                            campus: campus,
                            accent: accent,
                            existingMeetings: model.visibleTimetable?.meetings.filter { $0 != slot.original } ?? [],
                            originalMeeting: slot.original,
                            close: { courseFormSlot = nil }
                        ) { meeting in
                            if let original = slot.original {
                                try model.updateCustomCourse(original, to: meeting, termID: slot.termID)
                            } else {
                                try model.addCustomCourse(meeting, termID: slot.termID)
                            }
                            chosenDay = meeting.weekday
                            if !meeting.weeks.contains(model.week), let firstWeek = meeting.weeks.first {
                                switchWeek(to: firstWeek)
                            }
                        }
                        if slot.original != nil {
                            Divider()
                            TwoTapConfirmationButton("删除自建课程", confirmation: "再次点击删除课程", systemImage: "trash", role: .destructive) {
                                guard let meeting = courseFormSlot?.original else { return }
                                do {
                                    try model.removeCustomCourse(meeting)
                                    courseFormSlot = nil
                                } catch { courseRemovalFailed = true }
                            }
                            .id(slot.original)
                        }
                    }
                }
            }
        }
        #if os(iOS)
        .toolbar(dynamicTypeSize.isAccessibilitySize && showsCoursePanel ? .hidden : .automatic, for: .tabBar)
        #endif
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: showsCoursePanel)
        .alert("无法删除课程", isPresented: $courseRemovalFailed) {
            Button("好", role: .cancel) {}
        }
        #if os(macOS)
        // Mac 的窗口能随意拖小：再窄，七列课程卡片放不下字；再矮，缩略图收着时课表也得上下滚
        .frame(minWidth: 360, minHeight: 520)
        #endif
    }

    private struct LoadKey: Equatable {
        let day: Date
        let trigger: UUID
    }

    // 仅改变课表的展示范围，今日安排、日历与提醒仍使用实际教学周。
    private var displayedMeetings: [CourseMeeting] {
        guard showOtherWeeks else { return model.weeklyMeetings }
        return model.visibleTimetable?.meetings.filter { !$0.weeks.isEmpty } ?? []
    }

    #if os(iOS) || os(macOS)
    private var adaptiveTimetable: some View {
        HStack(spacing: 0) {
            timetablePage
            if showsInspector {
                inspector
                    #if os(macOS)
                    .frame(width: 280)
                    #else
                    .frame(width: 304)
                    #endif
                    .padding(.leading, 4)
                    .padding(.trailing, 14)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .background(AppPaletteBackground())
        .adaptiveLayout($fitsInspector) { size in
            #if os(macOS)
            size.width >= 980
            #else
            size.width >= 980 && size.width > size.height
            #endif
        }
        .onChange(of: displayedMeetings) { _, meetings in
            if fitsInspector, let selectedMeeting, !meetings.contains(selectedMeeting) {
                self.selectedMeeting = nil
            }
        }
        .onChange(of: model.week) { if fitsInspector { selectedMeeting = nil } }
    }

    private var inspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(selectedMeeting == nil ? "今日安排" : "课程详情")
                    .font(.title2.bold())
                    .frame(minHeight: Self.buttonSize)
                    .accessibilityAddTraits(.isHeader)
                if let meeting = selectedMeeting {
                    courseDetails(meeting)
                        .padding(16)
                        .background(inspectorCardBackground)
                        .id(meeting)
                } else {
                    TimelineView(.everyMinute) { context in
                        summary(at: context.date)
                    }
                }
            }
            #if os(macOS)
            .padding(.vertical, Self.topPadding)
            #else
            .padding(.vertical, 18)
            #endif
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var inspectorCardBackground: some View {
        let shape = RoundedRectangle(cornerRadius: 20)
        return shape.fill(surface)
            #if os(macOS)
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(Color.primary.opacity(0.55))
                }
            }
            #endif
    }

    private func nextClass(at now: Date, fallback: WatchSnapshot.Schedule?) -> CampusShortcutData.Entry? {
        var schedule = fallback
        if model.isCurrentTerm, let calendar = model.calendar, let timetable = model.visibleTimetable {
            schedule = WatchScheduleBuilder.make(meetings: timetable.meetings, calendar: calendar, campus: campus)
        }
        guard let schedule else { return nil }
        return try? CampusShortcutData.next(schedule, after: model.clock(now))
    }

    @ViewBuilder
    private func summary(at now: Date) -> some View {
        let content = companion()?.content
        let next = nextClass(at: now, fallback: content?.schedule)
        let exam = try? CampusShortcutData.nextExam(content?.exams ?? [], after: now)
        summaryCard("下一节课", icon: "book.closed") {
            eventSummary(next, empty: "暂无后续课程")
        }
        Button { openTool(.exams) } label: {
            summaryCard("近期考试", icon: "list.clipboard", link: true) {
                eventSummary(exam, empty: content?.exams == nil ? "查看考试安排" : "暂无后续考试")
            }
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .modifier(DesktopCardHover(radius: 20))
        #endif
        let tasks = upcomingTasks(at: now)
        summaryCard("待办任务", icon: "checkmark.square") {
            if tasks.isEmpty {
                Text("暂无已知截止时间").foregroundStyle(.secondary)
            } else {
                ForEach(tasks, id: \.tool) { item in
                    Button { openTool(item.tool) } label: {
                        HStack {
                            Text(item.tool.title).font(.headline)
                            Spacer()
                            Text("\(item.count) 项").foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    #if os(macOS)
                    .modifier(DesktopCardHover(radius: 10))
                    #endif
                }
            }
        }
    }

    private func upcomingTasks(at now: Date) -> [(tool: CampusTool, count: Int)] {
        CampusTool.allCases.filter(\.usesMiniCard).compactMap { tool in
            if let review {
                guard !review.disconnectedPlatforms.contains(tool),
                      now < review.learningDate.addingTimeInterval(2 * 86400) else { return nil }
                return (tool, tool == .chaoxing || tool == .zhihuishu ? 2 : 1)
            }
            guard let learningCampus, learningCampus.isLearningSignedIn(tool) else { return nil }
            let count = learningCampus.upcomingDeadlines(for: tool, now: now).count
            return count > 0 ? (tool, count) : nil
        }
    }

    private func summaryCard<Content: View>(_ title: LocalizedStringKey, icon: String, link: Bool = false,
                                             @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(title, systemImage: icon).font(.headline).foregroundStyle(accent)
                Spacer()
                if link { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }
            }
            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(inspectorCardBackground)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func eventSummary(_ entry: CampusShortcutData.Entry?, empty: LocalizedStringKey) -> some View {
        if let entry, let start = entry.start {
            Text(entry.name).font(.title3.bold())
            Text(start, format: .dateTime.month().day().weekday().hour().minute())
                .environment(\.timeZone, TimetableCampus.calendar.timeZone)
                .foregroundStyle(.secondary)
            if let location = entry.location {
                Label(location, systemImage: "mappin.and.ellipse").foregroundStyle(.secondary)
            }
        } else {
            Text(empty).foregroundStyle(.secondary)
        }
    }
    #endif

    private var timetablePage: some View {
        GeometryReader { viewport in
            #if os(iOS)
            // Wide phone layouts can reach the rounded screen corners without a top status bar.
            let headerInset: CGFloat = viewport.size.width > viewport.size.height ? 12 : 0
            #else
            let headerInset: CGFloat = 0
            #endif
            ScrollView {
                TimelineView(.everyMinute) { context in
                    let now = model.clock(context.date)
                    let currentWeek = model.currentWeek(at: now)
                    let today = Self.weekdayIndex(of: now)
                    #if os(macOS)
                    let textScale = 1 + min(max((viewport.size.width - 700) / 525, 0), 1) * 0.55
                    #elseif os(iOS)
                    // Measure the capped grid, not the full display: split windows must stay readable.
                    let gridWidth = min(max(viewport.size.width - Self.pageMargin * 2, 0), fitsInspector ? 1220 : 850)
                    let textScale: CGFloat = UIDevice.current.userInterfaceIdiom == .pad
                        ? 1 + min(max((gridWidth - 500) / 350, 0), 1) * 0.5
                        : 1
                    #else
                    let textScale: CGFloat = 1
                    #endif

                    // 一屏放得下时，把课表拉伸到刚好填满可视区域（标签栏以上）。
                    // 少算 1pt，免得取整后内容比屏幕高出一点点，整页又能上下拖动
                    FillingVStack(
                        spacing: 12,
                        minHeight: viewport.size.height - Self.topPadding - Self.bottomPadding - 1
                    ) {
                        top(currentWeek: currentWeek, today: today)
                            .padding(.horizontal, headerInset)
                            .padding(.top, headerInset)

                        content(now: now, today: currentWeek == model.week ? today : nil, textScale: textScale)
                    }
                    .task(id: LoadKey(day: TimetableCampus.calendar.startOfDay(for: now), trigger: model.loadTrigger)) {
                        await model.load()
                    }
                }
                #if os(macOS)
                .frame(maxWidth: 1220)
                .padding(.horizontal, 20)
                #else
                .frame(maxWidth: fitsInspector ? 1220 : 850)
                .padding(.horizontal, Self.pageMargin)
                #endif
                .padding(.top, Self.topPadding)
                .padding(.bottom, Self.bottomPadding)
                .frame(maxWidth: .infinity)
                .onGeometryChange(for: Bool.self) { proxy in
                    guard let visible = proxy.bounds(of: .timetableViewport) else { return false }
                    return proxy.size.height > visible.height + 0.5
                } action: { overflows in
                    pageOverflows = overflows
                }
            }
            // 放得下时整页既不滚动也不回弹；只有真放不下（横屏、超大字号）才能滚
            .scrollBounceBehavior(.basedOnSize, axes: .vertical)
        }
        .coordinateSpace(.timetableViewport)
        .background(AppPaletteBackground())
        .tint(accent)
        #if !os(visionOS)
        .sensoryFeedback(.selection, trigger: model.week)
        .sensoryFeedback(.impact(weight: .light), trigger: stripFeedback)
        #endif
        .onChange(of: dynamicTypeSize.isAccessibilitySize) { _, _ in
            isWeekStripVisible = false
            stripDrag = 0
        }
        .onChange(of: model.selectedTerm?.id) { _, _ in chosenDay = nil }
        .onChange(of: isDraggingStrip) { _, dragging in
            // 正常松手时 onEnded 已经收拾好了；这里只处理手势半路被打断
            if !dragging {
                if timetableDrag == .weekStrip {
                    settleStrip(flipping: false, velocity: 0)
                }
                timetableDrag = nil
            }
        }
        .onDisappear { refreshTask?.cancel() }
        .allowsHitTesting(!showsCoursePanel)
        .accessibilityHidden(showsCoursePanel)
    }

    // MARK: - 顶部：周次即标题

    private func header(currentWeek: Int?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            titleRow

            if model.visibleTimetable != nil {
                if !dynamicTypeSize.isAccessibilitySize {
                    weekRow(currentWeek: currentWeek)
                } else if let currentWeek, currentWeek != model.week || chosenDay != nil {
                    weekControls(currentWeek: currentWeek)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
    }

    private var titleRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                titleContent
                headerActions
            }
            VStack(alignment: .trailing, spacing: 8) {
                titleContent
                headerActions
            }
        }
    }

    private var titleContent: some View {
        Group {
            if model.visibleTimetable != nil {
                weekTitle
            } else {
                Text("课表").font(.largeTitle.bold())
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            if !model.terms.isEmpty {
                Section("选择学期") { termChoices }
            }
        }
        .accessibilityValue(Text(verbatim: model.selectedTerm?.name ?? ""))
        .accessibilityActions { termChoices }
        .accessibilityAddTraits(.isHeader)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var headerActions: some View {
        if fitsInspector {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    selectedMeeting = nil
                    hidesAgenda.toggle()
                }
            } label: {
                Image(systemName: "sidebar.trailing")
                    .frame(width: Self.buttonSize, height: Self.buttonSize)
                    .background(surface, in: Circle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(accent)
            #if os(macOS)
            .help(hidesAgenda ? Text("显示今日安排") : Text("收起侧栏"))
            #endif
            .accessibilityLabel(hidesAgenda ? Text("显示今日安排") : Text("收起侧栏"))
        }
        if dynamicTypeSize.isAccessibilitySize && model.visibleTimetable != nil {
            HStack(spacing: 0) {
                weekArrow("上一周", icon: "chevron.backward", offset: -1)
                weekArrow("下一周", icon: "chevron.forward", offset: 1)
                Divider().frame(height: 20)
                refreshButton
            }
            .background(surface, in: Capsule())
            .overlay { Capsule().strokeBorder(.primary.opacity(0.07)) }
        } else {
            refreshButton
        }
    }

    private var termChoices: some View {
        ForEach(model.terms, id: \.id) { term in
            Button {
                model.choose(term)
            } label: {
                if model.selectedTerm?.id == term.id {
                    Label(term.name, systemImage: "checkmark")
                } else {
                    Text(term.name)
                }
            }
        }
    }

    // Both layouts use a button so a menu's own long press cannot intercept term selection.
    private var weekTitle: some View {
        Button {
            if dynamicTypeSize.isAccessibilitySize {
                showsWeekPicker = true
            } else {
                toggleWeekStrip()
            }
        } label: {
            if dynamicTypeSize.isAccessibilitySize {
                HStack(spacing: 6) {
                    Text("第 \(model.week) 周").font(.title.bold())
                    Image(systemName: "chevron.down").font(.system(size: 16, weight: .semibold))
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text("第 ")
                        RollingNumber(model.week)
                        Text(" 周")
                    }
                    .font(.title.bold())
                    Image(systemName: "chevron.down")
                        .font(.footnote.bold())
                        .rotationEffect(.degrees(180 * min(stripProgress, 1)))
                }
                .fixedSize()
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(accent)
        .accessibilityLabel(Text("第 \(model.week) 周"))
        .accessibilityIdentifier("timetable.week")
        .accessibilityHint(dynamicTypeSize.isAccessibilitySize ? "选择教学周" :
            (isWeekStripVisible ? "收起每周缩略图" : "展开每周缩略图"))
        .macTooltip("点按选择教学周，右键切换学期")
        .confirmationDialog("选择教学周", isPresented: $showsWeekPicker) {
            ForEach(1...max(model.weekCount, 1), id: \.self) { week in
                Button("第 \(week) 周") { switchWeek(to: week) }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func weekRow(currentWeek: Int?) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                weekDateRange
                weekControls(currentWeek: currentWeek)
            }

            VStack(alignment: .trailing, spacing: 8) {
                weekDateRange
                weekControls(currentWeek: currentWeek)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var weekDateRange: some View {
        dateRange
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func weekControls(currentWeek: Int?) -> some View {
        HStack(spacing: 8) {
            if let currentWeek, currentWeek != model.week || (dynamicTypeSize.isAccessibilitySize && chosenDay != nil) {
                Button {
                    chosenDay = nil
                    switchWeek(to: currentWeek)
                } label: {
                    Text(dynamicTypeSize.isAccessibilitySize ? "回到今天" : "回到本周")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 12)
                        .frame(minHeight: Self.compactButtonHeight)
                        .background(accent.opacity(0.12), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(accent)
                .keyboardShortcut(shortcut("t"))
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }

            if !dynamicTypeSize.isAccessibilitySize { weekStepper }
        }
    }

    @ViewBuilder
    private var dateRange: some View {
        if let start = model.date(on: .monday), let end = model.date(on: .sunday) {
            // 每个数字占固定宽度，换周时只有数字在滚，“月”“日”不挪位置
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                RollingNumber(start.month, order: model.week)
                Text("月", tableName: "TimetableDates")
                RollingNumber(start.day, order: model.week)
                Text("日 – ", tableName: "TimetableDates")
                RollingNumber(end.month, order: model.week)
                Text("月", tableName: "TimetableDates")
                RollingNumber(end.day, order: model.week)
                Text("日", tableName: "TimetableDates")
            }
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("\(start.month)月\(start.day)日至\(end.month)月\(end.day)日"))
        } else if model.isCurrentTerm && model.calendar == nil {
            Text("暂时无法获取教学周日期")
        }
    }

    private var weekStepper: some View {
        HStack(spacing: 0) {
            weekArrow("上一周", icon: "chevron.backward", offset: -1)
            Divider()
                .frame(height: 16)
            weekArrow("下一周", icon: "chevron.forward", offset: 1)
        }
        .background(surface, in: Capsule())
        .overlay { Capsule().strokeBorder(.primary.opacity(0.07)) }
    }

    private func weekArrow(_ title: LocalizedStringKey, icon: String, offset: Int) -> some View {
        let next = model.week + offset
        let isEnabled = (1...max(model.weekCount, 1)).contains(next)

        return Button {
            // A keyboard shortcut can outlive the layout that registered it.
            switchWeek(to: model.week + offset)
        } label: {
            Image(systemName: icon)
                .font(dynamicTypeSize.isAccessibilitySize ? .system(size: 18, weight: .semibold) : .footnote.bold())
                .frame(width: Self.arrowWidth, height: dynamicTypeSize.isAccessibilitySize ? Self.buttonSize : Self.compactButtonHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(accent.opacity(isEnabled ? 1 : 0.3))
        .disabled(!isEnabled)
        .keyboardShortcut(shortcut(offset < 0 ? .leftArrow : .rightArrow))
        .accessibilityIdentifier(offset < 0 ? "timetable.previousWeek" : "timetable.nextWeek")
        .accessibilityLabel(title)
        .accessibilityInputLabels([Text(title), offset < 0 ? Text("上周") : Text("下周")])
        .macTooltip(title)
    }

    private var refreshButton: some View {
        let problem = model.problem
        let signInRequired = problem == .signInRequired
        let label = Group {
            if model.isLoading || refreshTask != nil {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: signInRequired ? "exclamationmark.triangle.fill" : "arrow.clockwise")
                    .font(dynamicTypeSize.isAccessibilitySize ? .system(size: 19, weight: .semibold) : .body.weight(.semibold))
            }
        }
        .frame(width: Self.buttonSize, height: Self.buttonSize)

        let fallback = label
            .background(signInRequired ? Color.yellow.opacity(0.24) : surface, in: Circle())
            .overlay { Circle().strokeBorder(.primary.opacity(signInRequired ? 0.1 : 0.07)) }

        return Button(action: refresh) {
            #if os(visionOS)
            fallback
            #else
            if dynamicTypeSize.isAccessibilitySize && model.visibleTimetable != nil && !signInRequired {
                label.contentShape(Rectangle())
            } else if signInRequired, #available(iOS 26.0, macOS 26.0, *) {
                label.glassEffect(.regular.tint(.yellow).interactive(), in: .circle)
            } else {
                fallback
            }
            #endif
        }
        .buttonStyle(.plain)
        .foregroundStyle(signInRequired ? Color.primary : accent)
        .keyboardShortcut(shortcut("r"))
        .accessibilityLabel(signInRequired ? "返回登录" : "刷新课表")
        .accessibilityHint(problem.map(Self.problemHint) ?? "重新获取教务课程")
        .macTooltip(problem.map(Self.problemHint) ?? "重新获取教务课程")
        .disabled(model.isLoading || refreshTask != nil)
    }

    private nonisolated static func problemHint(_ problem: TimetableModel.Problem) -> LocalizedStringKey {
        switch problem {
        case .signInRequired: "登录已失效，点按返回登录"
        case .teachingUnavailable: "教务系统暂不可用，点按重试"
        case .queryMismatch: "教务返回的查询条件不匹配，点按重试"
        case .unreadable: "无法解析课表，点按重试"
        case .network, .unavailable: "暂时无法获取课表，点按重试"
        }
    }

    // MARK: - 每周缩略图

    /// 标题和日期，以及夹在日期和“周一 … 周日”之间的每周缩略图
    private func top(currentWeek: Int?, today: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            header(currentWeek: currentWeek)
                .contentShape(Rectangle())
                .gesture(timetableDragGesture(allowsWeekSwipe: false), including: stripGestureMask)

            if model.visibleTimetable != nil && !dynamicTypeSize.isAccessibilitySize {
                revealingStrip(currentWeek: currentWeek, today: today)
            }
        }
    }

    /// 缩略图一直在布局里，只是高度跟着展开程度变：收起时为 0，拖动时跟着手指走，
    /// 下面的课表随之压缩，整页始终不上下移动
    private func revealingStrip(currentWeek: Int?, today: Int) -> some View {
        let progress = stripProgress

        return weekStrip(currentWeek: currentWeek, today: today, isRevealed: progress > 0)
            .padding(.top, 12)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { height in
                stripHeight = height
            }
            // 裁剪框贴着底边：缩略图像抽屉一样从标题底下跟着手指滑出来，而不是原地被一点点揭开。
            // 拉过头时框比内容高，缩略图再往下多走一点
            .frame(height: stripHeight * progress, alignment: .bottom)
            .clipped()
            // 裁剪框也一起加宽，缩略图滑动时才能铺到屏幕边缘
            .padding(.horizontal, -Self.pageMargin)
            .allowsHitTesting(isWeekStripVisible && !isDraggingStrip)
            .accessibilityHidden(!isWeekStripVisible)
    }

    /// 缩略图展开了多少：0 收起，1 完全展开；拉过头时略大于 1（带阻力）
    private var stripProgress: CGFloat {
        let height = max(stripHeight, 1)
        let pulled = (isWeekStripVisible ? height : 0) + stripDrag
        guard pulled > height else { return max(pulled, 0) / height }

        // 完全展开后还能再往下拉一点，但越拉越沉，最多再多出三成，松手弹回去
        let limit = height * 0.3
        let excess = pulled - height
        return 1 + limit * (1 - 1 / (excess / limit * 0.5 + 1)) / height
    }

    /// 往哪个方向拖算是切换：收起时往下，展开时往上
    private var stripDirection: CGFloat {
        isWeekStripVisible ? -1 : 1
    }

    /// 标题和课表共用垂直手势，只有课表网格响应横滑换周。
    private func timetableDragGesture(allowsWeekSwipe: Bool) -> some Gesture {
        // 用整页可视区域的坐标量拖动距离。缩略图展开时课表会被往下挤：要是按课表自己的坐标量，
        // 手指往下走、课表也往下走，量出来的位移被抵掉一半，缩略图就一帧大一帧小地来回跳
        DragGesture(minimumDistance: 4, coordinateSpace: NamedCoordinateSpace.timetableViewport)
            .updating($isDraggingStrip) { _, dragging, _ in
                dragging = true
            }
            .onChanged { value in
                let translation = value.translation
                if timetableDrag == nil {
                    if abs(translation.height) > abs(translation.width) {
                        timetableDrag = pageOverflows || dynamicTypeSize.isAccessibilitySize ? .ignored : .weekStrip
                    } else {
                        timetableDrag = allowsWeekSwipe ? .switchWeek : .ignored
                    }
                }
                guard timetableDrag == .weekStrip else { return }

                // 跟手阶段直接更新高度，避免继承其他界面变化的动画。
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    stripDrag = translation.height
                }

                let armed = translation.height * stripDirection > stripHeight / 3
                if armed != stripArmed {
                    stripArmed = armed
                    if armed { stripFeedback += 1 }
                }
            }
            .onEnded { value in
                let drag = timetableDrag
                timetableDrag = nil

                if drag == .switchWeek {
                    let distance = value.translation.width
                    let projected = value.predictedEndTranslation.width
                    let swiped = abs(distance) >= 44
                    let flicked = abs(distance) >= 16 && abs(projected) >= 80 && distance * projected > 0
                    if swiped || flicked {
                        switchWeek(to: model.week + (distance < 0 ? 1 : -1))
                    }
                    return
                }

                guard drag == .weekStrip else { return }
                let dragged = value.translation.height * stripDirection > stripHeight / 3
                let flung = value.predictedEndTranslation.height * stripDirection > stripHeight
                let flips = dragged || flung

                // 拖过位置时已经震过；只是甩了一下才切换的，这里补一下
                if flips && !stripArmed { stripFeedback += 1 }
                settleStrip(flipping: flips, velocity: value.velocity.height)
            }
    }

    /// 松手后弹到展开或收起。手指的速度换算成弹簧的初速度，动画接着手势的势头走，不会顿一下
    private func settleStrip(flipping flips: Bool, velocity: CGFloat) {
        let height = max(stripHeight, 1)
        let from = stripProgress * height
        let to: CGFloat = isWeekStripVisible != flips ? height : 0
        let remaining = to - from
        // 初速度以“剩下要走的距离”为单位；限一下，免得猛甩时冲得太远
        let initialVelocity = abs(remaining) > 1 ? min(max(velocity / remaining, -4), 4) : 0
        let animation: Animation? = reduceMotion
            ? nil
            : .interpolatingSpring(duration: 0.42, bounce: 0.16, initialVelocity: Double(initialVelocity))

        stripArmed = false
        withAnimation(animation) {
            if flips { isWeekStripVisible.toggle() }
            stripDrag = 0
        }
    }

    /// 一屏放不下、需要上下滚动时，把拖动让给滚动；这时点标题展开。
    /// 拖到一半页面变得放不下时（小屏展开缩略图）不改，免得手势被半路掐断
    private var stripGestureMask: GestureMask {
        if isDraggingStrip { return .all }
        return pageOverflows || dynamicTypeSize.isAccessibilitySize || model.visibleTimetable == nil ? .subviews : .all
    }

    private func weekStrip(currentWeek: Int?, today: Int, isRevealed: Bool) -> some View {
        let weekCount = max(model.weekCount, 1)
        return TimetableWeekStrip(
            meetings: model.visibleTimetable?.meetings ?? [],
            weekCount: weekCount,
            calendar: model.calendar,
            selectedWeek: model.week,
            currentWeek: currentWeek,
            todayColumn: today,
            courseOrder: courseOrder,
            accent: accent,
            surface: surface,
            margin: Self.pageMargin,
            isRevealed: isRevealed,
            onSelect: { switchWeek(to: $0) }
        )
        // 拖动时这里每一帧都会重新创建；数据和选中状态没变就整条跳过，不重排、不重画
        .equatable()
    }

    // MARK: - 课表主体

    @ViewBuilder
    private func content(now: Date, today: Int?, textScale: CGFloat) -> some View {
        if model.visibleTimetable != nil {
            if dynamicTypeSize.isAccessibilitySize {
                agenda(now: now, today: today)
                    // FillingVStack 用零高度探测最小尺寸，日程必须保留完整内容高度才能滚到底。
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .top)
            } else {
                TimetableWeekGrid(
                    meetings: displayedMeetings,
                    days: weekDays(today: today),
                    week: model.week,
                    campus: campus,
                    now: now,
                    courseOrder: courseOrder,
                    accent: accent,
                    textScale: textScale,
                    selected: showsInspector ? selectedMeeting : nil,
                    onSelect: { selectedMeeting = $0 },
                    onSelectEmptySlot: { weekday, sections in
                        guard let term = model.selectedTerm else { return }
                        courseFormSlot = CourseFormSlot(termID: term.id, week: model.week, weekday: weekday, sections: sections)
                    }
                )
                .contentShape(Rectangle())
                .simultaneousGesture(timetableDragGesture(allowsWeekSwipe: true))
                .overlay {
                    if displayedMeetings.isEmpty {
                        Text(model.visibleTimetable?.meetings.isEmpty == true ? "这个学期没有课程安排" : "本周没有课程安排")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(.regularMaterial, in: Capsule())
                            .allowsHitTesting(false)
                    }
                }
            }
        } else if let problem = model.problem {
            ContentUnavailableView {
                Label(problemTitle(problem), systemImage: problem == .network ? "wifi.slash" : "exclamationmark.triangle")
            } description: {
                switch problem {
                case .signInRequired: Text("请重新登录后再查看课表")
                case .teachingUnavailable: Text("学校登录仍然有效，教务恢复后即可继续查看")
                case .network: Text("请检查网络后重试")
                case .queryMismatch: Text("请刷新学期列表后重新选择学期。")
                case .unreadable: Text("请在教务系统网页核对该学期的课表。")
                case .unavailable: Text("请稍后重试，或在教务系统网页查看课表。")
                }
            } actions: {
                switch problem {
                case .signInRequired: Button("返回登录", action: onSignOut)
                case .teachingUnavailable, .network, .queryMismatch, .unreadable, .unavailable: Button("重试", action: refresh)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Group {
                if model.loadInterrupted {
                    Button("重新获取", action: refresh).buttonStyle(.bordered)
                } else if model.isLoading || !model.hasLoadedTerms || model.selectedTerm != nil {
                    ProgressView("正在加载课表")
                } else {
                    ContentUnavailableView("暂无可用学期", systemImage: "calendar.badge.exclamationmark")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func problemTitle(_ problem: TimetableModel.Problem) -> String {
        switch problem {
        case .signInRequired: "登录已失效"
        case .teachingUnavailable: "教务系统暂不可用"
        case .queryMismatch: "教务返回的查询条件不匹配"
        case .unreadable: "无法解析课表"
        case .network, .unavailable: "暂时无法获取课表"
        }
    }

    // MARK: - 按天查看

    private func agenda(now: Date, today: Int?) -> some View {
        let day = chosenDay ?? Weekday(rawValue: (today ?? 0) + 1) ?? .monday
        let meetings = displayedMeetings.filter { $0.weekday == day }
        let entries = meetings.flatMap { meeting in
            TimetableCampus.runs(meeting.sections).map { (meeting: meeting, sections: $0) }
        }.sorted { $0.sections.lowerBound < $1.sections.lowerBound }

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                dayArrow(day, offset: -1)
                VStack(spacing: 2) {
                    Text(TimetableWeekGrid.weekdayTitles[day.rawValue - 1]).font(.headline)
                    if let date = model.date(on: day) {
                        Text("\(date.month)月\(date.day)日").font(.subheadline)
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                dayArrow(day, offset: 1)
            }
            .padding(6)
            .background(surface, in: RoundedRectangle(cornerRadius: 20))

            if entries.isEmpty {
                Text("当天没有课程安排").foregroundStyle(.secondary).padding()
            }
            ForEach(entries.indices, id: \.self) { index in
                let entry = entries[index]
                agendaCard(entry.meeting, sections: entry.sections, now: now, isToday: today == day.rawValue - 1)
            }

            Button {
                guard let term = model.selectedTerm else { return }
                let occupied = Set(meetings.filter { $0.weeks.contains(model.week) }.flatMap(\.sections))
                let slot = TimetableWeekGrid.slots(for: meetings).first { occupied.isDisjoint(with: $0) }
                courseFormSlot = CourseFormSlot(termID: term.id, week: model.week, weekday: day, sections: slot ?? 1...2)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus").font(.system(size: 18, weight: .semibold))
                    Text("添加课程").font(.body.weight(.medium))
                }
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(surface, in: RoundedRectangle(cornerRadius: 20))
                .contentShape(Rectangle())
            }
            .disabled(model.selectedTerm == nil)
        }
    }

    private func dayArrow(_ day: Weekday, offset: Int) -> some View {
        let next = Weekday(rawValue: day.rawValue + offset)
        let week = model.week + (next == nil ? offset : 0)
        return Button {
            switchWeek(to: week)
            chosenDay = next ?? (offset < 0 ? .sunday : .monday)
        } label: {
            Image(systemName: offset < 0 ? "chevron.backward" : "chevron.forward")
                .font(.system(size: 20, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .disabled(!(1...max(model.weekCount, 1)).contains(week))
        .accessibilityLabel(offset < 0 ? "前一天" : "后一天")
    }

    private func agendaCard(_ meeting: CourseMeeting, sections: ClosedRange<Int>, now: Date, isToday: Bool) -> some View {
        let interval = campus.classTime(sections: sections, location: meeting.location)
        let clock = TimetableCampus.calendar.dateComponents([.hour, .minute], from: now)
        let minute = (clock.hour ?? 0) * 60 + (clock.minute ?? 0)
        let tint = CourseTint(name: meeting.name, order: courseOrder)
        let active = meeting.weeks.contains(model.week)
        return Button {
            selectedMeeting = meeting
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Capsule().fill(active ? tint.dot(colorScheme) : Color.gray).frame(width: 6, height: 22)
                        .accessibilityHidden(true)
                    Text(interval.map(TimetableCampus.timeLabel) ?? String(localized: "第 \(ranges(Array(sections))) 节"))
                        .font(.subheadline.weight(.semibold)).monospacedDigit()
                }
                if active, isToday, interval?.contains(minute) == true {
                    Text("正在上课").font(.subheadline.weight(.medium))
                }
                Text(meeting.name).font(.title3.bold())
                if let location = meeting.location, !location.isEmpty {
                    Text(location).foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.leading)
            .foregroundStyle(active || contrast == .increased ? Color.primary : Color.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(active ? surface : Color.gray.opacity(0.14), in: RoundedRectangle(cornerRadius: 20))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityInputLabels([Text(verbatim: meeting.name), Text("第\(sections.lowerBound)节\(meeting.name)")])
        .accessibilityHint(active ? "查看课程详情" : "所选周不上课")
    }

    /// `today`：今天是周几（周一 = 0）；显示的不是本周时为 nil
    private func weekDays(today: Int?) -> [TimetableWeekGrid.Day] {
        let dates = [
            model.date(on: .monday), model.date(on: .tuesday), model.date(on: .wednesday),
            model.date(on: .thursday), model.date(on: .friday), model.date(on: .saturday),
            model.date(on: .sunday)
        ]

        return dates.enumerated().map { index, date in
            TimetableWeekGrid.Day(
                title: TimetableWeekGrid.weekdayTitles[index],
                dayOfMonth: date.map { Int($0.day) },
                isToday: index == today
            )
        }
    }

    /// Calendar 的 weekday 是 1 = 周日 … 7 = 周六，换成 周一 = 0 … 周日 = 6
    private static func weekdayIndex(of date: Date) -> Int {
        (TimetableCampus.calendar.component(.weekday, from: date) + 5) % 7
    }

    /// 按整个学期的课程名排序取色，切换周次时同一门课颜色不变
    private var courseOrder: [String: Int] {
        model.courseOrder
    }

    // MARK: - 切换

    /// 换周都走这里（上一周、下一周、回到本周、点缩略图）：
    /// 两周都有的课不动，没有了的课淡出，新出现的课浮上来，数字滚到新的值
    private func switchWeek(to week: Int) {
        guard week != model.week, (1...max(model.weekCount, 1)).contains(week) else { return }
        AppDebug.performance.emitEvent("WeekSwitchAccepted")
        withAnimation(reduceMotion ? nil : Self.weekAnimation) {
            model.week = week
        }
    }

    /// 键盘快捷键，和 Mac 自带的日历一致：⌘← ⌘→ 上下周，⌘T 回到本周，⌘R 刷新。iPad 接键盘也能用。
    /// 课程详情盖在上面时先不响应，免得在详情后面悄悄换了周
    private func shortcut(_ key: KeyEquivalent) -> KeyboardShortcut? {
        !showsCoursePanel ? KeyboardShortcut(key, modifiers: .command) : nil
    }

    /// 点标题展开或收起每周缩略图
    private func toggleWeekStrip() {
        guard model.visibleTimetable != nil else { return }
        withAnimation(reduceMotion ? nil : Self.stripAnimation) {
            isWeekStripVisible.toggle()
        }
    }

    private func coursePanel<Content: View>(close: @escaping () -> Void, @ViewBuilder content: () -> Content) -> some View {
        let panel = content()
        return ZStack {
            Color.black.opacity(0.36)
                .ignoresSafeArea()
                .onTapGesture(perform: close)
                .accessibilityHidden(true)

            // Keep a single form instance mounted while the keyboard changes the available height.
            ScrollView {
                panel
                    .padding(20)
                    .background(surface, in: RoundedRectangle(cornerRadius: 24))
                    .contentShape(RoundedRectangle(cornerRadius: 24))
                    .padding(16)
            }
            #if !os(visionOS)
            .scrollDismissesKeyboard(.interactively)
            #endif
            .frame(maxWidth: 472)
            .defaultScrollAnchor(.center, for: .alignment)
            .scrollBounceBehavior(.basedOnSize)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape, close)
        }
        .transition(.opacity)
    }

    private func courseDetails(_ meeting: CourseMeeting) -> some View {
        let weekday = TimetableWeekGrid.column(of: meeting).map { TimetableWeekGrid.weekdayTitles[$0] } ?? ""
        let times = TimetableCampus.runs(meeting.sections).map { sections in
            campus.classTime(sections: sections, location: meeting.location)
                .map(TimetableCampus.timeLabel) ?? String(localized: "时间待定")
        }
        let tint = CourseTint(name: meeting.name, order: courseOrder)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Circle()
                    .fill(meeting.weeks.contains(model.week) ? tint.dot(colorScheme) : Color.gray)
                    .frame(width: 12, height: 12)
                    .accessibilityHidden(true)
                Text(meeting.name)
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button("关闭", systemImage: "xmark") { selectedMeeting = nil }
                    .labelStyle(.iconOnly)
                    .font(dynamicTypeSize.isAccessibilitySize ? .system(size: 18, weight: .semibold) : .body)
                    .buttonStyle(.plain)
                    .foregroundStyle(accent)
                    .frame(width: Self.buttonSize, height: Self.buttonSize)
                    .contentShape(Rectangle())
                    // 按 Esc 关掉
                    .keyboardShortcut(.cancelAction)
            }
            Divider()
            LabeledContent {
                VStack(alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .trailing, spacing: 2) {
                    Text("\(weekday) 第 \(ranges(meeting.sections)) 节")
                    Text(times.isEmpty ? String(localized: "时间待定") : times.joined(separator: "、"))
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
            } label: {
                Label("时间", systemImage: "clock")
            }

            if !meeting.weeks.isEmpty {
                detailRow("教学周", systemImage: "calendar", value: String(localized: "第 \(ranges(meeting.weeks)) 周"))
            }
            if let location = meeting.location, !location.isEmpty {
                ClassroomLocationRow(location: location)
            }
            if let teacher = meeting.teacher, !teacher.isEmpty {
                detailRow("教师", systemImage: "person", value: teacher)
            }
            if let teachingClass = meeting.teachingClass, !teachingClass.isEmpty {
                detailRow("教学班", systemImage: "person.3", value: teachingClass)
            }
            if model.isCustomCourse(meeting) {
                Divider()
                Button("编辑", systemImage: "pencil") {
                    guard let term = model.selectedTerm,
                          let first = meeting.sections.min(), let last = meeting.sections.max() else { return }
                    courseFormSlot = CourseFormSlot(
                        termID: term.id, week: model.week, weekday: meeting.weekday,
                        sections: first...last, original: meeting
                    )
                    selectedMeeting = nil
                }
                .buttonStyle(.plain)
                .foregroundStyle(accent)
            }
        }
    }

    private func detailRow(_ title: LocalizedStringKey, systemImage: String, value: String) -> some View {
        LabeledContent {
            Text(value)
                .multilineTextAlignment(dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
        } label: {
            Label(title, systemImage: systemImage)
        }
    }

    private func ranges(_ numbers: [Int]) -> String {
        TimetableCampus.runs(numbers).map { group in
            group.lowerBound == group.upperBound
                ? "\(group.lowerBound)"
                : "\(group.lowerBound)–\(group.upperBound)"
        }
        .joined(separator: "、")
    }

    private func refresh() {
        guard refreshTask == nil, !model.isLoading else { return }
        if model.problem == .signInRequired {
            onSignOut()
            return
        }
        refreshTask = Task {
            defer { refreshTask = nil }
            await CampusSession.$isManualRefresh.withValue(true) {
                await model.load(refresh: true)
            }
        }
    }

    // MARK: - 颜色

    private var surface: Color {
        .fiveEggsSecondarySystemGroupedBackground
    }

    private var accent: Color {
        palette.accent(in: colorScheme, contrast: contrast)
    }
}

struct ClassroomLocationRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let location: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsAlternate = false

    var body: some View {
        LabeledContent {
            if let alternate = TimetableClassroom.code(fromName: location) ?? TimetableClassroom.name(fromCode: location) {
                Button {
                    showsAlternate.toggle()
                } label: {
                    ZStack(alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .trailing) {
                        Text(location)
                            .opacity(showsAlternate ? 0 : 1)
                        Text(alternate)
                            .opacity(showsAlternate ? 1 : 0)
                    }
                    .multilineTextAlignment(dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: showsAlternate)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel(Text(showsAlternate ? alternate : location))
                .accessibilityHint("切换教室名称和编号")
            } else {
                Text(location)
                    .multilineTextAlignment(dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
            }
        } label: {
            Label("地点", systemImage: "mappin.and.ellipse")
        }
    }
}

/// 竖直排列子视图；总高度不足 `minHeight` 时把最后一个子视图拉伸到填满。
/// 超出时各自保持最小高度，交给外层 ScrollView 滚动（横屏、大字体、出现错误提示时）。
private struct FillingVStack: Layout {
    var spacing: CGFloat
    var minHeight: CGFloat

    struct Measurement {
        let width: CGFloat
        let spacing: CGFloat
        let minHeight: CGFloat
        let heights: [CGFloat]
    }

    func makeCache(subviews: Subviews) -> Measurement? { nil }

    func updateCache(_ cache: inout Measurement?, subviews: Subviews) {
        cache = nil
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Measurement?) -> CGSize {
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let sizes = measure(width: width, subviews: subviews)
        cache = Measurement(width: width, spacing: spacing, minHeight: minHeight, heights: sizes)
        let total = sizes.reduce(0, +) + spacing * CGFloat(max(subviews.count - 1, 0))
        return CGSize(width: width, height: total)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Measurement?) {
        // Consume only the matching sizing pass. A new proposal or changed
        // subviews must measure again, including after Dynamic Type changes.
        let heights: [CGFloat]
        if let cached = cache, cached.width == bounds.width, cached.spacing == spacing,
           cached.minHeight == minHeight, cached.heights.count == subviews.count {
            heights = cached.heights
        } else {
            heights = measure(width: bounds.width, subviews: subviews)
        }
        cache = nil
        var y = bounds.minY
        for (subview, height) in zip(subviews, heights) {
            subview.place(
                at: CGPoint(x: bounds.minX, y: y),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: height)
            )
            y += height + spacing
        }
    }

    private func measure(width: CGFloat, subviews: Subviews) -> [CGFloat] {
        guard let last = subviews.last else { return [] }
        var heights = subviews.dropLast().map {
            $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        }
        let used = heights.reduce(0, +) + spacing * CGFloat(subviews.count - 1)
        let lastMinimum = last.sizeThatFits(ProposedViewSize(width: width, height: 0)).height
        heights.append(max(lastMinimum, minHeight - used))
        return heights
    }
}

private extension NamedCoordinateSpace {
    /// 课表页的可视区域，不随内容滚动；拿来判断一屏放不放得下
    nonisolated static var timetableViewport: NamedCoordinateSpace { .named("timetableViewport") }
}

private extension View {
    /// 鼠标停一会儿弹出的提示，只在 Mac 上加：`help` 同时会写成无障碍提示，
    /// iPhone 上这些按钮的提示已经单独写好了
    @ViewBuilder
    func macTooltip(_ text: LocalizedStringKey) -> some View {
        #if os(macOS)
        help(text)
        #else
        self
        #endif
    }
}

extension TimetableModel {
    static var demo: TimetableModel {
        let term = AcademicTerm(id: "2026-2027-1", name: String(localized: "2026–2027 第一学期"))
        let previous = AcademicTerm(id: "2025-2026-2", name: String(localized: "2025–2026 第二学期"))
        let date = try! AcademicDate(yyyyMMdd: "20261126")
        let now = TimetableCampus.calendar.date(from: DateComponents(year: 2026, month: 11, day: 26, hour: 10, minute: 30))!
        let calendar = try! TeachingCalendar(referenceDate: date, referenceWeek: 13, totalWeeks: 22)
        let weeks = Array(1...16)
        let meetings = [
            CourseMeeting(name: String(localized: "大学英语"), weekday: .monday, weeks: weeks, sections: [1, 2], location: String(localized: "教四楼 204")),
            CourseMeeting(name: String(localized: "大学物理"), weekday: .monday, weeks: weeks, sections: [5, 6], location: String(localized: "教三楼 201")),
            CourseMeeting(name: String(localized: "线性代数"), weekday: .tuesday, weeks: weeks, sections: [3, 4], location: String(localized: "教四楼 206")),
            CourseMeeting(name: String(localized: "高等数学"), weekday: .wednesday, weeks: weeks, sections: [1, 2],
                          teacher: String(localized: "李老师"), location: String(localized: "教三楼 302")),
            CourseMeeting(name: String(localized: "程序设计基础"), weekday: .wednesday, weeks: weeks.filter { $0 != 14 }, sections: [5, 6],
                          teacher: String(localized: "王老师"), location: String(localized: "实验中心 405")),
            CourseMeeting(name: String(localized: "程序设计基础"), weekday: .wednesday, weeks: [14], sections: [5, 6],
                          teacher: String(localized: "王老师"), location: String(localized: "教三楼 201")),
            CourseMeeting(name: String(localized: "线性代数"), weekday: .wednesday, weeks: weeks, sections: [9, 10], location: String(localized: "教四楼 206")),
            CourseMeeting(name: String(localized: "高等数学"), weekday: .thursday, weeks: weeks, sections: [3, 4], location: String(localized: "教三楼 302")),
            CourseMeeting(name: String(localized: "大学英语"), weekday: .thursday, weeks: weeks, sections: [7, 8], location: String(localized: "教四楼 204")),
            CourseMeeting(name: String(localized: "体育"), weekday: .friday, weeks: weeks, sections: [3, 4], location: String(localized: "南区田径场")),
            CourseMeeting(name: String(localized: "程序设计基础"), weekday: .friday, weeks: weeks, sections: [5, 6], location: String(localized: "实验中心 405")),
            CourseMeeting(name: String(localized: "大学物理"), weekday: .saturday, weeks: weeks, sections: [1, 2], location: String(localized: "教三楼 201")),
            // 只占第 12 节，用来确认会填满 20:30 那一整格
            CourseMeeting(name: String(localized: "跟我学摄影"), weekday: .sunday, weeks: weeks, sections: [12], location: String(localized: "线上")),
            // 双周才有，翻周时能看到卡片淡出、浮现
            CourseMeeting(name: String(localized: "形势与政策"), weekday: .tuesday, weeks: [2, 4, 6, 8, 10, 12, 14, 16],
                          sections: [7, 8], location: String(localized: "教三楼 106"))
        ]
        return TimetableModel(
            fetchTerms: { AcademicTermList(terms: [term, previous], selectedTermID: term.id) },
            fetchTimetable: { Timetable(term: $0, meetings: $0 == term ? meetings : []) },
            fetchCalendar: { calendar },
            clock: { _ in now }
        )
    }
}

#if DEBUG
#Preview("课表") {
    @Previewable @State var model = TimetableModel.demo
    TimetableView(model: model, onSignOut: {})
}

#Preview("课表 辅助功能大字号") {
    @Previewable @State var model = TimetableModel.demo
    TimetableView(model: model, onSignOut: {})
        .dynamicTypeSize(.accessibility3)
}
#endif
