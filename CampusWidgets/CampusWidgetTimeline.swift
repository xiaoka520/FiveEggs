import Foundation
import WidgetKit
#if os(watchOS)
import RelevanceKit
#endif

struct CampusWidgetEntry: TimelineEntry {
    let date: Date
    let kind: CampusWidgetKind
    let events: [CampusWidgetEvent]
    let todayCourses: [CampusWidgetEvent]
    let hasData: Bool
    let relevance: TimelineEntryRelevance?

    var first: CampusWidgetEvent? { events.first }

    #if os(watchOS)
    var upcomingClass: CampusWidgetEvent? {
        kind == .timetable ? CampusWidgetEvent.nextClass(in: events, at: date) : nil
    }
    #endif
}

struct CampusWidgetProvider: TimelineProvider {
    let kind: CampusWidgetKind
    private let calendar = WatchSnapshot.calendar

    func placeholder(in context: Context) -> CampusWidgetEntry {
        preview()
    }

    func getSnapshot(in context: Context, completion: @escaping (CampusWidgetEntry) -> Void) {
        completion(context.isPreview ? preview() : entry(at: .now, data: CampusWidgetStore.read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<CampusWidgetEntry>) -> Void) {
        completion(timeline(at: .now, data: CampusWidgetStore.read()))
    }

    func timeline(at now: Date, data: CampusWidgetData?) -> Timeline<CampusWidgetEntry> {
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        let dayAfterTomorrow = calendar.date(byAdding: .day, value: 1, to: tomorrow)!
        let days = kind == .timetable ? courseDays(around: now, count: 9, data: data) : []
        let events = kind == .timetable ? days.dropLast().flatMap { $0 } : allEvents(around: now, data: data)
        let changes = events.flatMap { event in
            [event.start, event.end, displayUntil(event), relevanceWindow(event)?.start]
                .compactMap { $0 }
        }
        let dates = Set([now, tomorrow] + changes.filter { now < $0 && $0 < dayAfterTomorrow }).sorted()
        // A timeline spans two calendar days. Reuse each day's lookahead for all
        // changes within it, keeping tomorrow's extra day at the end of the range.
        let nextEvents = kind == .timetable ? days.dropFirst().flatMap { $0 } : events
        let todayCourses = days.first ?? []
        let tomorrowCourses = days.dropFirst().first ?? []
        let entries = dates.map { date in
            entry(at: date, data: data, candidates: date < tomorrow ? events : nextEvents,
                  today: date < tomorrow ? todayCourses : tomorrowCourses)
        }
        return Timeline(entries: entries, policy: .after(dayAfterTomorrow))
    }

    func entry(at date: Date, data: CampusWidgetData?) -> CampusWidgetEntry {
        entry(at: date, data: data, candidates: allEvents(around: date, data: data),
              today: kind == .timetable ? courses(on: date, schedule: data?.schedule) : [])
    }

    private func entry(at date: Date, data: CampusWidgetData?, candidates: [CampusWidgetEvent],
                       today: [CampusWidgetEvent]) -> CampusWidgetEntry {
        let events = candidates.filter { displayUntil($0).map { $0 > date } ?? false }
        let relevance = entryRelevance(events, at: date)
        let hasData = switch kind {
        case .timetable: data?.schedule != nil
        case .exams: data?.exams != nil
        case .laundry: data?.washers != nil
        }
        return CampusWidgetEntry(date: date, kind: kind, events: events,
                                 todayCourses: today, hasData: hasData, relevance: relevance)
    }

    private func entryRelevance(_ events: [CampusWidgetEvent], at date: Date) -> TimelineEntryRelevance? {
        #if os(watchOS)
        if kind == .timetable {
            guard let start = CampusWidgetEvent.nextClass(in: events, at: date)?.start else { return nil }
            return TimelineEntryRelevance(score: 100, duration: start.timeIntervalSince(date))
        }
        #endif
        let end = events.compactMap(relevanceWindow).filter { $0.start <= date && date < $0.end }.map(\.end).max()
        return end.map { TimelineEntryRelevance(score: kind == .exams ? 100 : 75, duration: $0.timeIntervalSince(date)) }
    }

    #if os(watchOS)
    func relevance() async -> WidgetRelevance<Void> {
        let now = Date.now
        let upcoming = allEvents(around: now, data: CampusWidgetStore.read())
            .compactMap(relevanceWindow)
            .filter { $0.end > now && $0.start < now.addingTimeInterval(48 * 3600) }
        return WidgetRelevance(upcoming.map { window in
            if #available(watchOS 26, *) {
                return WidgetRelevanceAttribute(context: .date(interval: window, kind: .scheduled))
            }
            return legacyRelevance(for: window)
        })
    }

    @available(watchOS, introduced: 11, deprecated: 26)
    private func legacyRelevance(for window: DateInterval) -> WidgetRelevanceAttribute<Void> {
        WidgetRelevanceAttribute(context: .date(from: window.start, to: window.end))
    }
    #endif

    private func allEvents(around date: Date, data: CampusWidgetData?) -> [CampusWidgetEvent] {
        switch kind {
        case .timetable:
            return courseDays(around: date, count: 8, data: data).flatMap { $0 }
        case .exams:
            return (data?.exams ?? []).compactMap { exam in
                guard let start = exam.start else { return nil }
                #if os(watchOS)
                let location = exam.location ?? ""
                #else
                let location = [exam.campus, exam.location].compactMap { $0 }.joined(separator: " ")
                #endif
                return CampusWidgetEvent(name: exam.name, location: location.isEmpty ? nil : location,
                                         start: start, end: exam.end ?? start)
            }
            .sorted { ($0.start ?? .distantFuture, $0.name) < ($1.start ?? .distantFuture, $1.name) }
        case .laundry:
            return (data?.washers ?? []).compactMap { washer in
                guard let end = washer.estimatedEnd else { return nil }
                return CampusWidgetEvent(name: washer.name, location: washer.location, start: nil, end: end,
                                         orderCreatedAt: washer.orderCreatedAt)
            }
            .sorted { ($0.end ?? .distantFuture, $0.name) < ($1.end ?? .distantFuture, $1.name) }
        }
    }

    private func courseDays(around date: Date, count: Int, data: CampusWidgetData?) -> [[CampusWidgetEvent]] {
        let day = calendar.startOfDay(for: date)
        return (0..<count).map { offset in
            courses(on: calendar.date(byAdding: .day, value: offset, to: day)!, schedule: data?.schedule)
        }
    }

    private func courses(on date: Date, schedule: WatchSnapshot.Schedule?) -> [CampusWidgetEvent] {
        let day = calendar.startOfDay(for: date)
        return (schedule?.courses(on: day) ?? []).map { course in
            let start = course.startMinute.map { day.addingTimeInterval(Double($0) * 60) }
            // Older phone snapshots carry the end as part of the display range.
            let endMinute = course.endMinute ?? course.time?.split(separator: "–").last.flatMap { part -> Int? in
                let time = part.split(separator: ":").compactMap { Int($0) }
                guard time.count == 2, (0..<24).contains(time[0]), (0..<60).contains(time[1]) else { return nil }
                return time[0] * 60 + time[1]
            }
            let end = endMinute.map { day.addingTimeInterval(Double($0) * 60) }
            return CampusWidgetEvent(name: course.name, location: course.location, start: start,
                                     end: end ?? start, detail: course.time ?? course.sections)
        }
    }

    private func displayUntil(_ event: CampusWidgetEvent) -> Date? {
        event.end.map { kind == .laundry ? $0.addingTimeInterval(10 * 60) : $0 }
    }

    private func relevanceWindow(_ event: CampusWidgetEvent) -> DateInterval? {
        #if os(watchOS)
        if kind == .timetable { return event.classWindow }
        #endif
        let lead: TimeInterval = switch kind {
        case .timetable: 20 * 60
        case .exams: 60 * 60
        case .laundry: 3 * 60
        }
        guard let anchor = kind == .laundry ? event.end : event.start else { return nil }
        let start = anchor.addingTimeInterval(-lead)
        let end = kind == .laundry ? anchor.addingTimeInterval(10 * 60) : anchor.addingTimeInterval(5 * 60)
        return DateInterval(start: start, end: end)
    }

    private func preview() -> CampusWidgetEntry {
        let now = Date.now
        #if os(watchOS)
        let start = now.addingTimeInterval(kind == .timetable ? 8 * 60 : 25 * 60)
        #else
        let start = now.addingTimeInterval(25 * 60)
        #endif
        let end = start.addingTimeInterval(95 * 60)
        let events: [CampusWidgetEvent] = switch kind {
        case .timetable:
            [.init(name: String(localized: "高等数学"), location: String(localized: "教一楼 305"), start: start, end: end),
             .init(name: String(localized: "大学英语"), location: String(localized: "教二楼 408"), start: end.addingTimeInterval(1200), end: nil),
             .init(name: String(localized: "大学物理"), location: String(localized: "教一楼 204"), start: end.addingTimeInterval(8100), end: nil)]
        case .exams:
            [.init(name: String(localized: "大学物理"), location: String(localized: "教一楼 204"), start: start, end: end)]
        case .laundry:
            [.init(name: String(localized: "07 号洗衣机"), location: String(localized: "北苑洗衣房"), start: nil, end: start)]
        }
        return CampusWidgetEntry(date: now, kind: kind, events: events,
                                 todayCourses: kind == .timetable ? events : [], hasData: true, relevance: nil)
    }
}
