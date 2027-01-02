import EventKit
import Foundation
import Testing
import WUSTFoundation
@testable import FiveEggs

@MainActor
struct AcademicCalendarTests {
    private let monday = WatchSnapshot.calendar.date(from: DateComponents(year: 2026, month: 3, day: 2))!

    @Test func gapsDoNotBecomeClassTimeOrLoseTeachers() throws {
        let calendar = try TeachingCalendar(referenceDate: AcademicDate(date: monday), referenceWeek: 1, totalWeeks: 18)
        let first = CourseMeeting(name: "实验", weekday: .monday, weeks: [1], sections: [5, 1, 2, 6, 5], teacher: "甲")
        let second = CourseMeeting(name: "数学", weekday: .tuesday, weeks: [1], sections: [3, 4], teacher: "乙")
        let result = try #require(WatchScheduleBuilder.build(meetings: [first, second], calendar: calendar, campus: .huangjiahu))
        #expect(result.meetings.map(\.sections) == [[1, 2], [5, 6], [3, 4]])
        let noon = monday.addingTimeInterval(12 * 3600)
        let next = try CampusShortcutData.next(result.schedule, after: noon)
        #expect(next.start == monday.addingTimeInterval(14 * 3600))
        var plan = AcademicEvents()
        plan.addCourses(term: "test", schedule: result.schedule, meetings: result.meetings)
        plan.addCourses(term: "test", schedule: result.schedule, meetings: result.meetings)
        #expect(plan.ordered.count == 3)
        #expect(!plan.ordered.contains { $0.start <= noon && $0.end > noon })
        #expect(plan.ordered.last?.notes?.contains("乙") == true)
        #expect(plan.ordered[1].notes?.contains("甲") == true)
    }

    @Test func sameTitleKeepsDifferentClassroomsAndPeriods() throws {
        func lesson(_ teacher: String, _ room: String, _ sections: [Int]) -> CourseMeeting {
            CourseMeeting(name: "实验", weekday: .monday, weeks: [1], sections: sections,
                          teacher: teacher, location: room)
        }
        let rows = [lesson("甲", "A", [1]), lesson("乙", "A", [1]), lesson("甲", "B", [1]), lesson("甲", "A", [2])]
        let column = TimetableWeekGrid.columns(for: rows, dayCount: 7, prioritizing: 1)[0]
        let items = column.flatMap(\.items)
        #expect(items.count == 3)
        #expect(items.contains { $0.meeting.location == "B" })
        #expect(items.contains { $0.sections == 2...2 })
    }

    @Test func classDaysUseCampusHoursAndActualWeekNumbers() throws {
        let calendar = try TeachingCalendar(referenceDate: AcademicDate(date: monday), referenceWeek: 1, totalWeeks: 18)
        let meeting = CourseMeeting(name: "高数", weekday: .monday, weeks: [1,3,3], sections: [1,2],
                                    teacher: "李老师", location: "教一楼")
        let unknown = CourseMeeting(name: "待定", weekday: .tuesday, weeks: [1], sections: [])
        let meetings = [meeting, unknown]
        let schedule = try #require(WatchScheduleBuilder.make(meetings: meetings, calendar: calendar, campus: .huangjiahu))
        var plan = AcademicEvents()
        plan.addCourses(term: "2026", schedule: schedule, meetings: meetings)
        #expect(plan.ordered.count == 2)
        #expect(plan.skipped == 1)
        #expect(plan.completeScopes.isEmpty)
        let first = try #require(plan.ordered.first)
        #expect(first.start == monday.addingTimeInterval(500 * 60))
        #expect(first.end == monday.addingTimeInterval(600 * 60))
        #expect(first.notes?.contains("李老师") == true)
        #expect(plan.ordered.last?.start == first.start.addingTimeInterval(14 * 86400))
    }

    @Test func examWithoutTimeIsSkippedAndSeatIsPrivate() throws {
        let fields = [ExamField(name: "课程名称", value: "英语"), ExamField(name: "场地", value: "教二楼"),
                      ExamField(name: "座位号", value: "PRIVATE_SEAT")]
        let exam = ExamArrangement(source: .centralized, fields: fields,
                                   timeRange: .init(start: monday, end: monday.addingTimeInterval(3600)))
        let pending = ExamArrangement(source: .centralized, fields: fields, timeRange: nil)
        var plan = AcademicEvents()
        plan.addExams(.init(query: .init(termID: "2026"), lists: [
            .init(source: .centralized, columns: [], arrangements: [exam, exam, pending])
        ]))
        #expect(plan.skipped == 1)
        #expect(plan.completeScopes.isEmpty)
        #expect(plan.ordered.count == 1)
        #expect(plan.ordered.first?.location == "教二楼")
        #expect(!String(decoding: ICalendar.data(plan.ordered), as: UTF8.self).contains("PRIVATE_SEAT"))
    }

    @Test func utf8FoldingEscapingAndUTC() throws {
        let title = String(repeating: "实验🧪", count: 15) + ",;\\\r\nBEGIN:VEVENT"
        let event = AcademicEvent(kind: .course, term: "2026", title: title, start: monday, end: monday.addingTimeInterval(3600),
                                  location: "A,B", notes: "一\n二")
        let text = try #require(String(data: ICalendar.data([event], now: monday), encoding: .utf8))
        #expect(text.hasSuffix("END:VCALENDAR\r\n"))
        #expect(text.components(separatedBy: "\r\n").allSatisfy { $0.utf8.count <= 75 })
        let unfolded = text.replacingOccurrences(of: "\r\n ", with: "")
        #expect(unfolded.contains("DTSTART:20260301T160000Z"))
        #expect(unfolded.contains("LOCATION:A\\,B\r\n"))
        #expect(unfolded.contains("DESCRIPTION:一\\n二"))
        #expect(unfolded.contains("\\,\\;\\\\\\nBEGIN:VEVENT"))
        #expect(unfolded.components(separatedBy: "\r\nBEGIN:VEVENT\r\n").count == 2)
        #expect(unfolded.contains("UID:\(event.id)@fiveeggs.listfx.top"))
    }
}

#if targetEnvironment(simulator)
extension AcademicCalendarTests {
    @Test(.enabled(if: EKEventStore.authorizationStatus(for: .event) == .fullAccess))
    func migratesLegacyLinksWithoutAdoptingManualEvents() async throws {
        let key = "test.calendar." + UUID().uuidString
        let defaults = UserDefaults.standard
        let store = EKEventStore()
        let calendar = EKCalendar(for: .event, eventStore: store)
        calendar.title = key
        calendar.source = try #require(store.defaultCalendarForNewEvents?.source)
        try store.saveCalendar(calendar, commit: true)
        defer {
            try? store.removeCalendar(calendar, commit: true)
            for suffix in ["calendar", "token", "items", "begin", "end"] {
                defaults.removeObject(forKey: key + "." + suffix)
            }
        }
        defaults.set(calendar.calendarIdentifier, forKey: key + ".calendar")
        defaults.set("legacy", forKey: key + ".token")
        let item = AcademicEvent(kind: .course, term: "2026", title: "高数", start: monday,
                                 end: monday.addingTimeInterval(3600), location: "教一", notes: nil)
        let manualURL = URL(string: "https://example.com")!
        for url in [URL(string: "fiveeggs-calendar://legacy/\(item.scope)/\(item.id)")!, manualURL] {
            let event = EKEvent(eventStore: store)
            event.calendar = calendar
            event.title = item.title
            event.startDate = item.start
            event.endDate = item.end
            event.location = item.location
            event.url = url
            try store.save(event, span: .thisEvent, commit: true)
        }
        func events() -> [EKEvent] {
            let reader = EKEventStore()
            guard let target = reader.calendar(withIdentifier: calendar.calendarIdentifier) else { return [] }
            return reader.events(matching: reader.predicateForEvents(withStart: item.start, end: item.end, calendars: [target]))
        }
        let writer = AcademicCalendarStore(key: key)
        try await writer.apply([item], scopes: [item.scope])
        try await writer.apply([item], scopes: [item.scope])
        #expect(events().count == 2)
        #expect(events().compactMap(\.url) == [manualURL])
        try await writer.apply([], scopes: [], remove: true)
        #expect(events().count == 1)
        #expect(events().first?.url == manualURL)

        // A newly inserted event has no legacy marker, even on its first save.
        try await writer.apply([item], scopes: [item.scope])
        try await AcademicCalendarStore(key: key).apply([item], scopes: [item.scope])
        #expect(events().count == 2)
        #expect(events().compactMap(\.url) == [manualURL])
    }
}
#endif
