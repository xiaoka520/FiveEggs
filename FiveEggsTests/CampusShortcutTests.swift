import AppIntents
import Foundation
import Testing
@testable import FiveEggs

@MainActor
struct CampusShortcutTests {
    private let monday = WatchSnapshot.calendar.date(from: DateComponents(year: 2026, month: 3, day: 2))!

    private func course(_ minute: Int?, week: Int = 1) -> WatchSnapshot.Course {
        .init(name: "高数", location: "教三楼", weekday: 1, weeks: [week], sections: "第 1、2 节",
              startMinute: minute, time: nil)
    }

    private func schedule(_ courses: [WatchSnapshot.Course]) -> WatchSnapshot.Schedule {
        .init(firstMonday: monday, totalWeeks: 3, courses: courses)
    }

    @Test func skipsStartedClassAndEmptyWeek() throws {
        let data = schedule([course(480), course(600, week: 3)])
        let next = try CampusShortcutData.next(data, after: monday.addingTimeInterval(8 * 3600))
        #expect(next.start == monday.addingTimeInterval(14 * 86400 + 10 * 3600))
        #expect(next.datedDescription.contains("教三楼"))
        #expect(next.datedDescription.hasPrefix(CampusShortcutData.dayLabel(monday.addingTimeInterval(14 * 86400))))
        let output = CampusEventResult(next)
        #expect(output.name == "高数")
        #expect(output.location == "教三楼")
        #expect(output.start == next.start)
        #expect(output.sections == "第 1、2 节")
    }

    @Test func sortsByBeijingTimeAndRespectsMidnight() throws {
        let data = schedule([course(600), course(480)])
        let entries = try CampusShortcutData.entries(data, on: monday.addingTimeInterval(86399))
        #expect(entries.first?.start == monday.addingTimeInterval(8 * 3600))
        #expect(try CampusShortcutData.entries(data, on: monday.addingTimeInterval(86400)).isEmpty)
    }

    @Test func distinguishesEmptyDayFromMissingTermAndUnknownTime() throws {
        let data = schedule([])
        #expect(try CampusShortcutData.entries(data, on: monday).isEmpty)
        #expect(throws: CampusShortcutData.Failure.outsideTerm) {
            try CampusShortcutData.entries(data, on: monday.addingTimeInterval(-1))
        }
        #expect(throws: CampusShortcutData.Failure.outsideTerm) {
            try CampusShortcutData.entries(data, on: monday.addingTimeInterval(21 * 86400))
        }
        #expect(throws: CampusShortcutData.Failure.noCourse) {
            try CampusShortcutData.next(data, after: monday)
        }
        #expect(throws: CampusShortcutData.Failure.unknownTime) {
            try CampusShortcutData.next(schedule([course(nil)]), after: monday)
        }
    }

    @Test func choosesEarliestFutureExamAndOmitsSeat() throws {
        func exam(_ start: Date?) -> WatchSnapshot.Exam {
            .init(name: "英语", time: nil, start: start, end: nil, location: nil, campus: "黄家湖", seat: "99号座位")
        }
        let exams = [exam(nil), exam(monday), exam(monday.addingTimeInterval(600)), exam(monday.addingTimeInterval(300))]
        let result = try CampusShortcutData.nextExam(exams, after: monday)
        #expect(result.start == monday.addingTimeInterval(300))
        #expect(result.location == "黄家湖")
        #expect(!result.description.contains("99号座位"))
        #expect(throws: CampusShortcutData.Failure.unknownTime) {
            try CampusShortcutData.nextExam([exam(nil)], after: monday)
        }
    }

    @Test func requiresLocalUnlock() {
        #expect(NextClassIntent.authenticationPolicy == .requiresLocalDeviceAuthentication)
        #expect(NextExamIntent.authenticationPolicy == .requiresLocalDeviceAuthentication)
        #expect(CampusCodeIntent.authenticationPolicy == .requiresLocalDeviceAuthentication)
    }
}
