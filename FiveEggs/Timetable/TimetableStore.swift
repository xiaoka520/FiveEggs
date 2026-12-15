import Foundation
import WUSTFoundation

enum WatchScheduleBuilder {
    static func make(meetings: [CourseMeeting], calendar teachingCalendar: TeachingCalendar,
                     campus: TimetableCampus) -> WatchSnapshot.Schedule? {
        guard let start = TimetableCampus.calendar.date(from: DateComponents(
                year: teachingCalendar.firstMonday.year,
                month: teachingCalendar.firstMonday.month,
                day: teachingCalendar.firstMonday.day
              )) else { return nil }
        let courses = meetings.map { meeting in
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
        return WatchSnapshot.Schedule(firstMonday: start, totalWeeks: teachingCalendar.totalWeeks, courses: courses)
    }
}

struct CustomCourseStore {
    let key: String?
    struct StoredCustomCourses: Codable {
        let entries: CloudTimetable.CustomCourses
        let legacy: [String: CloudTimetable.Version<[CourseMeeting]>]
    }

    func read() -> StoredCustomCourses {
        Self.decode(key.flatMap { UserDefaults.standard.data(forKey: $0) })
    }

    static func decode(_ data: Data?) -> StoredCustomCourses {
        let decoder = JSONDecoder()
        let versioned = data.flatMap {
            try? decoder.decode([String: CloudTimetable.Version<[CourseMeeting]>].self, from: $0)
        }
        let unversioned = data.flatMap { try? decoder.decode([String: [CourseMeeting]].self, from: $0) }
        let legacy = versioned ?? unversioned?.mapValues { .init(value: $0, modifiedAt: .distantPast) } ?? [:]
        let stored = data.flatMap { try? decoder.decode(StoredCustomCourses.self, from: $0) }
        return stored ?? StoredCustomCourses(entries: CloudTimetable.migrateCourses(legacy), legacy: legacy)
    }

    func save(_ value: StoredCustomCourses) throws {
        guard let key else { return }
        UserDefaults.standard.set(try JSONEncoder().encode(value), forKey: key)
    }
}

final class TimetableStore {
    typealias CachedSchedule = CloudTimetable.Schedule
    let cache: CampusCache?
    init(cache: CampusCache?) { self.cache = cache }
    private var cloudSnapshotCache: (state: CampusCache.State, disk: CloudTimetable)?

    func terms() async -> AcademicTermList? {
        await cache?.read(AcademicTermList.self, key: "timetable.terms", query: true)
    }

    func schedule(_ termID: String) async -> CachedSchedule? {
        await cache?.read(CachedSchedule.self, key: "timetable.schedule", query: termID)
    }

    func save(_ terms: AcademicTermList, expected: CampusCache.State?) async -> Bool {
        await cache?.write(terms, key: "timetable.terms", query: true, expected: expected) == true
    }

    func save(_ schedule: CachedSchedule, expected: CampusCache.State?) async -> Bool {
        await cache?.write(schedule, key: "timetable.schedule", query: schedule.timetable.term.id, expected: expected) == true
    }

    func invalidate() { cloudSnapshotCache = nil }

    func cloudSnapshot() async -> CloudTimetable {
        guard !Task.isCancelled, let cache else { return CloudTimetable() }
        let state = await cache.state()
        if let cached = cloudSnapshotCache, cached.state == state { return cached.disk }
        var disk = CloudTimetable()
        guard let terms = await cache.read(AcademicTermList.self, key: "timetable.terms", query: true),
              let termsDate = await cache.modificationDate(key: "timetable.terms", query: true) else { return disk }
        disk.terms = .init(value: terms, modifiedAt: cacheVersion(termsDate))
        for term in terms.terms {
            guard !Task.isCancelled else { return CloudTimetable() }
            guard let schedule = await cache.read(CachedSchedule.self, key: "timetable.schedule", query: term.id),
                  let date = await cache.modificationDate(key: "timetable.schedule", query: term.id) else { continue }
            disk.schedules[term.id] = .init(value: schedule, modifiedAt: cacheVersion(date))
        }
        guard await cache.state() == state, !Task.isCancelled else { return CloudTimetable() }
        cloudSnapshotCache = (state, disk)
        return disk
    }

    private func cacheVersion(_ date: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate * 1_000).rounded() / 1_000)
    }

    func apply(_ cloud: CloudTimetable, expected: CampusCache.State,
               checkActive: () throws -> Void, applyTerms: (AcademicTermList) -> Void) async throws {
        guard let cache else { return }
        if let terms = cloud.terms {
            try checkActive()
            if try await cache.writeFromSync(terms.value, key: "timetable.terms", query: true,
                                             modifiedAt: terms.modifiedAt, expected: expected) {
                guard await cache.state().generation == expected.generation else { throw CancellationError() }
                try checkActive()
                applyTerms(terms.value)
            }
        }
        for (termID, schedule) in cloud.schedules {
            guard termID == schedule.value.timetable.term.id else { continue }
            try checkActive()
            _ = try await cache.writeFromSync(schedule.value, key: "timetable.schedule", query: termID,
                                              modifiedAt: schedule.modifiedAt, expected: expected)
        }
        guard await cache.state().generation == expected.generation else { throw CancellationError() }
        try checkActive()
    }
}
