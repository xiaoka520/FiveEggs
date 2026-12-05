import Foundation
import Testing
import WUSTFoundation
@testable import FiveEggs

@MainActor
struct CloudTimetableSyncTests {
    @Test func keepsEachTermsNewestScheduleAndPreservesCourseDeletion() {
        let first = AcademicTerm(id: "first", name: "First")
        let second = AcademicTerm(id: "second", name: "Second")
        let course = CourseMeeting(name: "Lab", weekday: .monday, weeks: [1], sections: [1])
        let older = Date(timeIntervalSinceReferenceDate: 1)
        let newer = Date(timeIntervalSinceReferenceDate: 2)
        let firstSchedule = CloudTimetable.Schedule(timetable: Timetable(term: first, meetings: [course]), calendar: nil)
        let secondSchedule = CloudTimetable.Schedule(timetable: Timetable(term: second, meetings: [course]), calendar: nil)
        let local = CloudTimetable(
            schedules: [first.id: .init(value: firstSchedule, modifiedAt: newer)],
            customCourses: [first.id: .init(value: [], modifiedAt: newer)]
        )
        let cloud = CloudTimetable(
            schedules: [
                first.id: .init(value: .init(timetable: Timetable(term: first, meetings: []), calendar: nil), modifiedAt: older),
                second.id: .init(value: secondSchedule, modifiedAt: older)
            ],
            customCourses: [first.id: .init(value: [course], modifiedAt: older)]
        )

        let result = local.merging(cloud: cloud)
        #expect(result.schedules[first.id]?.value == firstSchedule)
        #expect(result.schedules[second.id]?.value == secondSchedule)
        #expect(result.customCourses[first.id]?.value == [])
        #expect(result.merging(cloud: result) == result)
    }

    @Test func combinesLegacyCustomCoursesWithoutAddingADuplicateOnRetry() {
        let lab = CourseMeeting(name: "Lab", weekday: .monday, weeks: [1], sections: [1])
        let lecture = CourseMeeting(name: "Lecture", weekday: .tuesday, weeks: [1], sections: [1])
        let local = CloudTimetable(customCourses: ["term": .init(value: [lab, lecture], modifiedAt: .distantPast)])
        let cloud = CloudTimetable(customCourses: ["term": .init(value: [lab], modifiedAt: .distantPast)])

        let result = local.merging(cloud: cloud)
        #expect(result.customCourses["term"]?.value == [lab, lecture])
        #expect(local.merging(cloud: result) == result)
    }
}
