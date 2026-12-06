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

    @Test func cloudSnapshotWithoutCachedTermsStillKeepsCustomCourses() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "CloudTimetableSyncTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        // A fresh ID per run: custom courses persist in UserDefaults, so a fixed ID would make
        // the second run append to the first run's course instead of starting empty.
        let cache = CampusCache(studentID: "custom-courses-\(UUID().uuidString)", root: root)
        let model = TimetableModel(
            fetchTerms: { AcademicTermList(terms: [], selectedTermID: nil) },
            fetchTimetable: { _ in throw CancellationError() },
            fetchCalendar: { throw CancellationError() },
            cache: cache
        )
        let course = CourseMeeting(name: "Custom", weekday: .monday, weeks: [1], sections: [1])
        try model.addCustomCourse(course, termID: "term")
        let snapshot = await model.cloudSnapshot()
        #expect(snapshot.customCourses["term"]?.value == [course])
        #expect(snapshot.terms == nil)
    }

    @Test func laundryCryptoCanSyncPreferencesWithoutACredential() async throws {
        let key = CloudPayloadCrypto.laundryKey(owner: "test-owner")
        let preferences = Data(#"{"followed":["machine-1"]}"#.utf8)
        let version = await CloudPayloadCrypto.localLaundry(
            nil, preferences: preferences,
            preferencesModifiedAt: Date(timeIntervalSinceReferenceDate: 5), key: key
        )
        #expect(version?.value.encryptedCredential == nil)
        #expect(version?.value.preferences == preferences)
        let opened = await CloudPayloadCrypto.openLaundry(try #require(version).value, key: key)
        #expect(opened.credential == nil)
        #expect(opened.preferences == preferences)
    }
}
