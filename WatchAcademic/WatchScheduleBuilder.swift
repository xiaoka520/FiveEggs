import Foundation
import WUSTFoundation

enum WatchScheduleBuilder {
    static func make(meetings: [CourseMeeting], calendar teachingCalendar: TeachingCalendar,
                     campus: TimetableCampus) -> WatchSnapshot.Schedule? {
        build(meetings: meetings, calendar: teachingCalendar, campus: campus)?.schedule
    }

    // Calendar notes and snapshot courses must stay in lockstep after splitting a day.
    static func build(meetings: [CourseMeeting], calendar teachingCalendar: TeachingCalendar,
                      campus: TimetableCampus) -> (schedule: WatchSnapshot.Schedule, meetings: [CourseMeeting])? {
        guard let start = TimetableCampus.calendar.date(from: DateComponents(
                year: teachingCalendar.firstMonday.year,
                month: teachingCalendar.firstMonday.month,
                day: teachingCalendar.firstMonday.day
              )) else { return nil }
        let segments = meetings.flatMap { meeting -> [CourseMeeting] in
            let ranges = TimetableCampus.runs(meeting.sections)
            guard ranges.count > 1 else { return [meeting] }
            return ranges.map { range in
                CourseMeeting(name: meeting.name, weekday: meeting.weekday, weeks: meeting.weeks,
                              sections: Array(range), courseID: meeting.courseID, teacher: meeting.teacher,
                              teachingClass: meeting.teachingClass, location: meeting.location)
            }
        }
        let courses = segments.map { meeting in
            let sections = meeting.sections.sorted()
            let time = sections.first.flatMap { first in
                sections.last.flatMap { campus.classTime(sections: first...$0, location: meeting.location) }
            }
            return WatchSnapshot.Course(
                name: meeting.name, location: academicText(meeting.location),
                weekday: meeting.weekday.rawValue, weeks: meeting.weeks,
                sections: sections.isEmpty ? "" : String(localized: "第 \(sections.map(String.init).joined(separator: String(localized: "、"))) 节"),
                startMinute: time?.lowerBound, time: time.map(TimetableCampus.timeLabel), endMinute: time?.upperBound
            )
        }
        return (WatchSnapshot.Schedule(firstMonday: start, totalWeeks: teachingCalendar.totalWeeks, courses: courses), segments)
    }

    static func exams(_ entries: [ExamArrangement]) -> [WatchSnapshot.Exam] {
        entries.map {
            WatchSnapshot.Exam(name: $0.courseName, time: academicText($0.timeText),
                               start: $0.timeRange?.start, end: $0.timeRange?.end,
                               location: academicText($0.location), campus: academicText($0.campus),
                               seat: academicText($0.seatNumber))
        }
    }

    static func examQuery(_ options: ExamQueryOptions) -> ExamQuery? {
        guard let term = options.selectedTermID ?? options.terms.first?.id else { return nil }
        let category = options.categories.contains { $0.id.isEmpty } ? nil : options.selectedCategoryID
        return ExamQuery(termID: term, categoryID: category)
    }
}

extension WatchSnapshot {
    func directAccess(manual: Bool, reachable: Bool, pending: Bool, context: Data?, now: Date = .now) -> AcademicAccess? {
        guard manual, !reachable, !pending, let content, let access = academicAccess,
              (0..<AcademicAccess.validity).contains(now.timeIntervalSince(sentAt)),
              access.binding.count == 32,
              (0...(content.schedule?.courses.count ?? 0)).contains(access.customCourses),
              (0...(content.exams?.count ?? 0)).contains(access.customExams),
              let context, let phone = try? JSONDecoder().decode(Self.self, from: context),
              phone.content != nil, phone.sentAt == sentAt, phone.academicAccess == access else { return nil }
        return access
    }
}
