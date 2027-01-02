import SwiftUI
import WUSTFoundation

/// 在课表上往下拉出来的每周缩略图条：左右滑动浏览，点一张切到那一周。
///
/// - 每张卡片左上是周次，右上是那周周一的日期（本周写“本周”），下面是一周的缩略课表。
/// - 选中的那周用主题色边框标记。
/// - 本周描一圈主题色细边；已经过去的周缩略图淡一些；没有课的周写“无课”。
/// - 课程和课表卡片同一色相，只是浓一点：缩成几个点大时，太浅的颜色在白底上认不出来。
///
/// 往下拖着展开时，外面每一帧都在重算。这里遵循 `Equatable`、外面套 `.equatable()`，
/// 输入没变就整条跳过，不跟着每一帧把整个学期重排、重画一遍。
struct TimetableWeekStrip: View, Equatable {
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    /// 整个学期的课；每周排哪些课在这里算
    let meetings: [CourseMeeting]
    let weekCount: Int
    /// 拿不到教学周日期（比如看的不是本学期）时为空，卡片上只写周次
    let calendar: TeachingCalendar?
    let selectedWeek: Int
    let currentWeek: Int?
    /// 今天是周几（周一 = 0），在本周那张缩略图里给这一列铺浅色底
    let todayColumn: Int?
    let courseOrder: [String: Int]
    let accent: Color
    let surface: Color
    /// 页面左右留白。外面会把缩略图条加宽到屏幕边缘，这里留出同样的边距，停下时第一张和页面内容对齐
    let margin: CGFloat
    /// 缩略图条有没有露出来。每次从收起变成露出，先无动画地跳到选中的那一周
    let isRevealed: Bool
    let onSelect: (Int) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var layouts = LayoutCache()

    private static let thumbnailSize = CGSize(width: 60, height: 50)
    private static let cornerRadius: CGFloat = 14

    /// 不比较 `onSelect`：外面每次传进来的都是新闭包，但做的事不变
    static func == (lhs: Self, rhs: Self) -> Bool {
        let sameData = lhs.meetings == rhs.meetings
            && lhs.weekCount == rhs.weekCount
            && lhs.calendar == rhs.calendar
            && lhs.courseOrder == rhs.courseOrder
        // Hidden thumbnails only provide height. Reveal reads the latest selection.
        let sameState = (!lhs.isRevealed || lhs.selectedWeek == rhs.selectedWeek)
            && lhs.currentWeek == rhs.currentWeek
            && lhs.todayColumn == rhs.todayColumn
            && lhs.isRevealed == rhs.isRevealed
        let sameLook = lhs.accent == rhs.accent
            && lhs.surface == rhs.surface
            && lhs.margin == rhs.margin
        return sameData && sameState && sameLook
    }

    var body: some View {
        let layout = layouts.layout(meetings: meetings, weekCount: weekCount, order: courseOrder, scheme: colorScheme, calendar: calendar)
        let rowCount = layout.rowCount
        let pages = layout.pages
        // scrollTransition 的闭包不在主线程上下文里调用，先拷成局部常量
        let reduceMotion = self.reduceMotion

        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(pages) { page in
                        card(page, rowCount: rowCount)
                            .id(page.number)
                            // 滑到屏幕边上的卡片稍微缩小、变淡，像是从边缘后面转出来
                            .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                                content
                                    .scaleEffect(phase.isIdentity || reduceMotion ? 1 : 0.9)
                                    .opacity(phase.isIdentity ? 1 : 0.45)
                            }
                    }
                }
                .scrollTargetLayout()
            }
            #if os(macOS)
            // Mac 接着鼠标时，`.hidden` 仍会显示常驻的滚动条，压在缩略图下沿。这里彻底不显示：
            // 触控板照样左右滑，鼠标按住 Shift 滚滚轮；换周时选中的那张也会自己滚到中间
            .scrollIndicators(.never)
            #else
            .scrollIndicators(.hidden)
            #endif
            .scrollTargetBehavior(.viewAligned)
            .contentMargins(.horizontal, margin, for: .scrollContent)
            .onAppear { jump(to: selectedWeek, with: proxy) }
            .onChange(of: isRevealed) { _, revealed in
                // 上次收起前可能左右翻到了别处；重新拉出来时回到正在看的那一周
                if revealed { jump(to: selectedWeek, with: proxy) }
            }
            .onChange(of: isRevealed ? selectedWeek : nil) { previous, current in
                guard previous != nil, let week = current else { return }
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) {
                    proxy.scrollTo(week, anchor: .center)
                }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    // MARK: - 卡片

    private func card(_ page: Page, rowCount: Int) -> some View {
        let isSelected = page.number == selectedWeek
        let isCurrent = page.number == currentWeek
        let isPast = !isSelected && currentWeek.map { page.number < $0 } == true
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)

        return Button {
            onSelect(page.number)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                caption(page, isCurrent: isCurrent, isPast: isPast)

                WeekThumbnail(
                    marks: page.marks,
                    rowCount: rowCount,
                    breaks: TimetableWeekGrid.sessionBreakRows,
                    todayColumn: isCurrent ? todayColumn : nil,
                    emptyFill: TimetableWeekGrid.emptyCellFill(colorScheme),
                    todayFill: TimetableWeekGrid.todayColumnFill(accent: accent, colorScheme)
                )
                .frame(width: Self.thumbnailSize.width, height: Self.thumbnailSize.height)
                .opacity(isPast ? 0.45 : 1)
                .overlay {
                    if page.courseCount == 0 {
                        Text("无课")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.secondary)
                    }
                }
            }
            .padding(8)
            .background { cardBackground(shape, isSelected: isSelected, isCurrent: isCurrent) }
            .contentShape(shape)
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel(accessibilityLabel(for: page, isCurrent: isCurrent))
        .accessibilityInputLabels([Text("第 \(page.number) 周"), Text("\(page.number) 周")])
        .accessibilityValue(page.courseCount == 0 ? "没有课" : "\(page.courseCount) 次课")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// 周次和日期共用一行，本周标记靠右。
    private func caption(_ page: Page, isCurrent: Bool, isPast: Bool) -> some View {
        let number = Text(verbatim: "\(page.number)").font(.subheadline.weight(.bold))
        let week = Text("周").font(.caption2.weight(.semibold))
        let detail: Text
        if let start = page.start {
            detail = Text(verbatim: "\(start.month)/\(start.day)").font(.caption2).foregroundColor(.secondary)
        } else {
            detail = Text(verbatim: "")
        }

        return HStack(alignment: .firstTextBaseline, spacing: 0) {
            if differentiate && page.number == selectedWeek {
                Image(systemName: "checkmark").font(.caption2.bold()).accessibilityHidden(true)
            }
            if isCurrent {
                Text("\(number)\(week)")
                Spacer(minLength: 2)
                Text("本周")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(accent)
            } else {
                Text("\(number)\(week)\(detail)")
            }
        }
            .foregroundStyle(isPast ? Color.secondary : Color.primary)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.65)
            .frame(width: Self.thumbnailSize.width, alignment: .leading)
    }

    private func cardBackground(_ shape: RoundedRectangle, isSelected: Bool, isCurrent: Bool) -> some View {
        shape.fill(surface)
            .overlay {
                shape.strokeBorder(
                    isSelected ? accent : isCurrent ? accent.opacity(0.55) : Color.primary.opacity(0.07),
                    lineWidth: isSelected || isCurrent ? 1.5 : 1
                )
            }
    }

    private func accessibilityLabel(for page: Page, isCurrent: Bool) -> String {
        var parts = [String(localized: "第 \(page.number) 周")]
        if let start = page.start {
            parts.append(String(localized: "\(start.month)月\(start.day)日起"))
        }
        if isCurrent {
            parts.append(String(localized: "本周"))
        }
        return parts.joined(separator: String(localized: "，"))
    }

    private func jump(to week: Int, with proxy: ScrollViewProxy) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            proxy.scrollTo(week, anchor: .center)
        }
    }

    // MARK: - 数据

    struct Page: Identifiable {
        let number: Int
        let start: AcademicDate?
        fileprivate let marks: [WeekThumbnail.Mark]
        /// 这周有几次课（同一时段的几门课分开算）
        let courseCount: Int
        var id: Int { number }
    }

    // Cache only logical rows and marks for the current strip. Selection,
    // accessibility and window geometry are applied at display time.
    @MainActor final class LayoutCache {
        private var last: Layout?

        func layout(meetings: [CourseMeeting], weekCount: Int, order: [String: Int], scheme: ColorScheme,
                    calendar: TeachingCalendar? = nil) -> Layout {
            if let last, last.weekCount == weekCount, last.scheme == scheme, last.calendar == calendar,
               last.order == order, last.meetings == meetings { return last }
            let result = Layout(meetings: meetings, weekCount: weekCount, order: order, scheme: scheme, calendar: calendar)
            last = result
            return result
        }
    }

    @MainActor final class Layout {
        fileprivate let meetings: [CourseMeeting]
        fileprivate let weekCount: Int
        fileprivate let order: [String: Int]
        fileprivate let scheme: ColorScheme
        fileprivate let calendar: TeachingCalendar?
        let rowCount: Int
        let pages: [Page]

        fileprivate init(meetings: [CourseMeeting], weekCount: Int, order: [String: Int], scheme: ColorScheme, calendar: TeachingCalendar?) {
            self.meetings = meetings
            self.weekCount = weekCount
            self.order = order
            self.scheme = scheme
            self.calendar = calendar
            rowCount = TimetableWeekGrid.slots(for: meetings).count
            pages = (1...max(weekCount, 1)).map {
                TimetableWeekStrip.page(for: $0, meetings: meetings, courseOrder: order, colorScheme: scheme, calendar: calendar)
            }
        }
    }

    private static func page(for week: Int, meetings: [CourseMeeting], courseOrder: [String: Int],
                             colorScheme: ColorScheme, calendar: TeachingCalendar?) -> Page {
        let columns = TimetableWeekGrid.columns(
            for: meetings.filter { $0.weeks.contains(week) },
            dayCount: TimetableWeekGrid.weekdayTitles.count
        )
        var marks: [WeekThumbnail.Mark] = []
        var courseCount = 0

        for (column, blocks) in columns.enumerated() {
            for block in blocks {
                courseCount += block.items.count
                guard let course = block.items.first?.meeting else { continue }
                let tint = CourseTint(name: course.name, order: courseOrder)
                marks.append(WeekThumbnail.Mark(column: column, rows: block.rows, color: tint.mark(colorScheme)))
            }
        }
        return Page(number: week, start: try? calendar?.date(inWeek: week, on: .monday), marks: marks, courseCount: courseCount)
    }
}

private extension CourseTint {
    /// 缩略图里一节课只有几个点大。课程卡片的底色太浅，白底上几乎看不出来，
    /// 这里用同一色相、浓一点的颜色
    func mark(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(hue: hue, saturation: 0.50, brightness: 0.55)
            : Color(hue: hue, saturation: 0.42, brightness: 0.90)
    }
}

/// 一周的缩略课表：7 列，每个时间段一行，有课的格子涂上课程颜色
private struct WeekThumbnail: View {
    struct Mark {
        let column: Int
        let rows: ClosedRange<Int>
        let color: Color
    }

    let marks: [Mark]
    let rowCount: Int
    /// 这些行下面是上午、下午、晚上的分界，缝留宽一点
    let breaks: Set<Int>
    let todayColumn: Int?
    let emptyFill: Color
    let todayFill: Color

    var body: some View {
        // 先拷成局部常量，绘制闭包里只用这些值
        let marks = self.marks
        let rowCount = max(self.rowCount, 1)
        let breaks = self.breaks
        let todayColumn = self.todayColumn
        let emptyFill = self.emptyFill
        let todayFill = self.todayFill

        Canvas { context, size in
            let gap: CGFloat = 1.5
            let sessionGap: CGFloat = 4
            let width = (size.width - gap * 6) / 7
            let rowGaps = (0..<(rowCount - 1)).map { breaks.contains($0) ? sessionGap : gap }
            let height = (size.height - rowGaps.reduce(0, +)) / CGFloat(rowCount)
            let tops = rowGaps.reduce(into: [CGFloat(0)]) { tops, spacing in
                tops.append(tops[tops.count - 1] + height + spacing)
            }

            func cell(_ column: Int, _ rows: ClosedRange<Int>) -> Path {
                let top = tops[rows.lowerBound]
                let rect = CGRect(
                    x: CGFloat(column) * (width + gap),
                    y: top,
                    width: width,
                    height: tops[rows.upperBound] + height - top
                )
                return Path(roundedRect: rect, cornerRadius: 1.5, style: .continuous)
            }

            for column in 0..<7 {
                let fill = column == todayColumn ? todayFill : emptyFill
                for row in 0..<rowCount {
                    context.fill(cell(column, row...row), with: .color(fill))
                }
            }
            for mark in marks where mark.column < 7 && mark.rows.upperBound < rowCount {
                context.fill(cell(mark.column, mark.rows), with: .color(mark.color))
            }
        }
        .accessibilityHidden(true)
    }
}
