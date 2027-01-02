import Foundation
import Testing
import WUSTFoundation
@testable import FiveEggs

@MainActor
struct CustomExamTests {
    @Test func examUsesEditedIntervalAndShanghaiMidnight() throws {
        let start = try #require(AcademicCalendar.shanghai.date(from: DateComponents(year: 2027, month: 1, day: 5)))
        let end = start.addingTimeInterval(5400)
        let timing = try #require(ExamTiming("2027-01-03 13:00~15:00", range: .init(start: start, end: end)))
        #expect(timing.daysUntilStart(from: start.addingTimeInterval(-1)) == 1)
        #expect(timing.phase(at: start) == .ongoing)
        #expect(timing.phase(at: end) == .finished)
        #expect(ExamTiming("2027年1月5日")?.start == start)
        #expect(ExamTiming("2027-02-29") == nil)
        #expect(ExamTiming("2027-01-05 25:10~15:00") == nil)
        #expect(ExamTiming("2027-01-05 12:00~11:00") == nil)
    }


    @Test func oldSyncOptionsPreserveChoicesAndRequireExamOptIn() throws {
        let old = Data(#"{"timetable":true,"customCourses":false,"preferences":false,"laundryAccount":true,"caches":false}"#.utf8)
        var options = try JSONDecoder().decode(CloudSyncOptions.self, from: old)
        #expect(options.customExams != true)
        #expect(options.customCourses == false && !options.preferences && !options.caches)
        options.customExams = true
        let data = try JSONEncoder().encode(options)
        #expect(try JSONDecoder().decode(CloudSyncOptions.self, from: data) == options)
    }

    @Test func campusAndRoomConversion() {
        var exam = CustomExam(term: "2026-1", campus: .qingshan)
        #expect(exam.arrangement.campus == "青山校区")
        exam.campus = "青山校区"
        #expect(exam.selectedCampus == .qingshan)
        #expect(exam.arrangement.campus == "青山校区")
        exam.campus = "校外考点"
        #expect(exam.arrangement.campus == "校外考点")
        #expect(exam.arrangement.timeText?.hasSuffix("08:00-09:40") == true)
        exam.room = " 11502 "
        #expect(exam.arrangement.location == "教一楼一区502")
        exam.room = "教一楼一区502"
        #expect(TimetableClassroom.code(fromName: exam.room) == "11502")
        exam.room = "30107"
        #expect(exam.arrangement.location == "教三楼107")
        exam.room = "体育馆"
        #expect(exam.arrangement.location == "体育馆")
        exam.useMorningSchedule(.huangjiahu)
        #expect(exam.arrangement.timeText?.hasSuffix("08:20-10:00") == true)
    }

    @Test func saveEditDeleteAndAccountIsolation() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func load(_ id: String) -> CustomExamStore { CustomExamStore(studentID: id, defaults: defaults) }
        let store = load("one")
        var exam = CustomExam(term: "2026-1", campus: .huangjiahu)
        exam.name = "   "
        #expect(throws: CocoaError.self) { try store.save(exam) }
        exam.name = " 英语 "
        exam.end = exam.start
        #expect(!exam.valid)
        exam.end = exam.start.addingTimeInterval(3600)
        try store.save(exam)
        #expect(load("two").entries.isEmpty)
        #expect(load("one").entries == [exam])
        exam.room = "教一"
        try store.save(exam)
        let restored = try #require(load("one").entries.first)
        #expect(load("one").entries.count == 1)
        #expect(store.exam(id: exam.id)?.room == "教一")
        #expect(restored.arrangement.termID == "2026-1")
        #expect(restored.arrangement.weekdayText != nil)
        #expect(restored.arrangement.location == "教一")
        #expect(restored.arrangement.courseName == "英语")
        #expect(restored.arrangement.timeText?.hasSuffix("08:20-09:20") == true)
        try store.save(exam, deleting: true)
        #expect(store.exam(id: exam.id) == nil)
        #expect(load("one").entries.isEmpty)
    }

    @Test func independentCalendarCleanupAndSeatPrivacy() throws {
        var exam = CustomExam(term: "2026-1", campus: .huangjiahu)
        exam.name = "英语"
        exam.room = "教一"
        exam.seat = "PRIVATE_SEAT"
        var plan = AcademicEvents()
        plan.addCustomExams([exam])
        let event = try #require(plan.ordered.first)
        #expect(event.start == exam.start)
        #expect(event.location == "黄家湖校区 教一")
        #expect(!event.title.contains("·"))
        let legacyTitle = event.title.replacingOccurrences(of: " 英语", with: " · 英语")
        #expect(event.id == AcademicEvent.digest(["exam", legacyTitle, String(event.start.timeIntervalSince1970)].joined(separator: "\n")))
        #expect(exam.arrangement.seatNumber == exam.seat)
        #expect(!String(decoding: ICalendar.data(plan.ordered), as: UTF8.self).contains(exam.seat))
        var empty = AcademicEvents()
        #expect(empty.completeScopes.isEmpty)
        empty.addCustomExams([])
        #expect(empty.completeScopes == [event.scope])
        #expect(empty.ordered.isEmpty)
    }
}
