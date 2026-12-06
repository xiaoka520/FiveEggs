import Foundation
import Observation
import WUSTFoundation

@Observable
final class TimetableModel {
    private let fetchTerms: () async throws -> AcademicTermList
    private let fetchTimetable: (AcademicTerm) async throws -> Timetable
    private let fetchCalendar: () async throws -> TeachingCalendar
    private let retryFailedRecovery: () -> Void
    private let cache: CampusCache?
    private let customCoursesKey: String?
    private let onLocalChange: () -> Void
    private var customCourses: [String: CloudTimetable.Version<[CourseMeeting]>]
    let clock: (Date) -> Date

    private var termList: AcademicTermList?
    private var timetable: Timetable?
    private var requestID: UUID?
    private var didFetchTerms = false
    private var lastFetchedTermID: String?
    private(set) var calendar: TeachingCalendar?
    private(set) var problem: Problem?
    private(set) var chosenTermID: String?
    var week = 1

    enum Problem {
        case unavailable
        /// WF confirmed school SSO, but the teaching system is in maintenance. Cached data
        /// stays visible and no re-login is requested.
        case teachingUnavailable
        case signInRequired
    }

    private typealias CachedSchedule = CloudTimetable.Schedule
    private var cloudSnapshotCache: (state: CampusCache.State, courses: [String: CloudTimetable.Version<[CourseMeeting]>], disk: CloudTimetable)?
    private var cacheRestoreTask: Task<Void, Never>?

    init(
        fetchTerms: @escaping () async throws -> AcademicTermList,
        fetchTimetable: @escaping (AcademicTerm) async throws -> Timetable,
        fetchCalendar: @escaping () async throws -> TeachingCalendar,
        retryFailedRecovery: @escaping () -> Void = {},
        cache: CampusCache? = nil,
        onLocalChange: @escaping () -> Void = {},
        clock: @escaping (Date) -> Date = { $0 }
    ) {
        self.fetchTerms = fetchTerms
        self.fetchTimetable = fetchTimetable
        self.fetchCalendar = fetchCalendar
        self.retryFailedRecovery = retryFailedRecovery
        self.cache = cache
        self.onLocalChange = onLocalChange
        let key = cache.map { "timetable.customCourses.\($0.studentID)" }
        customCoursesKey = key
        customCourses = key.flatMap { UserDefaults.standard.data(forKey: $0) }
            .flatMap { data in
                let decoder = JSONDecoder()
                if let versioned = try? decoder.decode([String: CloudTimetable.Version<[CourseMeeting]>].self, from: data) {
                    return versioned
                }
                return (try? decoder.decode([String: [CourseMeeting]].self, from: data))?
                    .mapValues { CloudTimetable.Version(value: $0, modifiedAt: .distantPast) }
            } ?? [:]
        self.clock = clock
        if cache != nil {
            cacheRestoreTask = Task { [weak self] in
                await self?.restoreCachedTerms()
            }
        }
    }

    convenience init(session: CampusSession, onLocalChange: @escaping () -> Void = {}) {
        self.init(
            fetchTerms: { try await session.request { try await $0.fetchAcademicTerms() } },
            fetchTimetable: { term in try await session.request { try await $0.fetchTimetable(term: term) } },
            fetchCalendar: { try await session.request { try await $0.fetchTeachingCalendar() } },
            retryFailedRecovery: { session.retryFailedRecovery() },
            cache: session.cache,
            onLocalChange: onLocalChange
        )
    }

    var terms: [AcademicTerm] { termList?.terms ?? [] }
    var isLoading: Bool { requestID != nil }
    var hasLoadedTerms: Bool { termList != nil }

    var selectedTerm: AcademicTerm? {
        terms.first { $0.id == chosenTermID }
            ?? terms.first { $0.id == termList?.selectedTermID }
    }

    var visibleTimetable: Timetable? {
        guard let term = selectedTerm else { return nil }
        let imported = timetable?.term.id == term.id ? timetable : nil
        let custom = customCourses[term.id]?.value ?? []
        guard imported != nil || !custom.isEmpty else { return nil }
        return Timetable(term: term, meetings: (imported?.meetings ?? []) + custom)
    }

    func companionSchedule() async -> WatchSnapshot.Schedule? {
        guard let termID = termList?.selectedTermID else { return nil }
        let cached = await cache?.read(CachedSchedule.self, key: "timetable.schedule", query: termID)
        let current = timetable?.term.id == termID ? timetable : cached?.timetable
        let teachingCalendar = (isCurrentTerm ? calendar : nil) ?? cached?.calendar
        guard let teachingCalendar, let current,
              let start = TimetableCampus.calendar.date(from: DateComponents(
                year: teachingCalendar.firstMonday.year,
                month: teachingCalendar.firstMonday.month,
                day: teachingCalendar.firstMonday.day
              )) else { return nil }
        let campus = UserDefaults.standard.string(forKey: TimetableCampus.storageKey)
            .flatMap(TimetableCampus.init(rawValue:)) ?? .huangjiahu
        let courses = (current.meetings + (customCourses[termID]?.value ?? [])).map { meeting in
            let sections = meeting.sections.sorted()
            let time = sections.first.flatMap { first in
                sections.last.flatMap { campus.classTime(sections: first...$0, location: meeting.location) }
            }
            return WatchSnapshot.Course(
                name: meeting.name, location: academicText(meeting.location),
                weekday: meeting.weekday.rawValue, weeks: meeting.weeks,
                sections: sections.isEmpty ? "" : "第 " + sections.map(String.init).joined(separator: "、") + " 节",
                startMinute: time?.lowerBound, time: time.map(TimetableCampus.timeLabel), endMinute: time?.upperBound
            )
        }
        return WatchSnapshot.Schedule(firstMonday: start, totalWeeks: teachingCalendar.totalWeeks, courses: courses)
    }

    func addCustomCourse(_ meeting: CourseMeeting, termID: String) throws {
        try updateCustomCourses((customCourses[termID]?.value ?? []) + [meeting], termID: termID)
    }

    func updateCustomCourse(_ original: CourseMeeting, to meeting: CourseMeeting, termID: String) throws {
        guard var courses = customCourses[termID]?.value, let index = courses.firstIndex(of: original) else {
            throw CustomCourseError.missing
        }
        courses[index] = meeting
        try updateCustomCourses(courses, termID: termID)
        week = min(week, weekCount)
    }

    private enum CustomCourseError: Error {
        case missing
    }

    func isCustomCourse(_ meeting: CourseMeeting) -> Bool {
        guard let term = selectedTerm else { return false }
        return customCourses[term.id]?.value.contains(meeting) == true
    }

    func removeCustomCourse(_ meeting: CourseMeeting) throws {
        guard let term = selectedTerm,
              var courses = customCourses[term.id]?.value,
              let index = courses.firstIndex(of: meeting) else { return }
        courses.remove(at: index)
        try updateCustomCourses(courses, termID: term.id)
        week = min(week, weekCount)
    }

    private func updateCustomCourses(_ courses: [CourseMeeting], termID: String) throws {
        var updated = customCourses
        let previous = updated[termID]?.modifiedAt ?? .distantPast
        updated[termID] = .init(value: courses, modifiedAt: max(.now, previous.addingTimeInterval(0.001)))
        try saveCustomCourses(updated)
        onLocalChange()
    }

    private func saveCustomCourses(_ updated: [String: CloudTimetable.Version<[CourseMeeting]>]) throws {
        if let customCoursesKey {
            let data = try JSONEncoder().encode(updated)
            UserDefaults.standard.set(data, forKey: customCoursesKey)
        }
        customCourses = updated
    }

    func cloudSnapshot() async -> CloudTimetable {
        guard !Task.isCancelled else { return CloudTimetable(customCourses: customCourses) }
        guard let cache else { return CloudTimetable(customCourses: customCourses) }
        let state = await cache.state()
        if let cached = cloudSnapshotCache, cached.state == state {
            var snapshot = cached.disk
            snapshot.customCourses = customCourses
            cloudSnapshotCache = (state, customCourses, cached.disk)
            return snapshot
        }
        var disk = CloudTimetable()
        guard let terms = await cache.read(AcademicTermList.self, key: "timetable.terms", query: true),
              let termsDate = await cache.modificationDate(key: "timetable.terms", query: true) else {
            var snapshot = disk
            snapshot.customCourses = customCourses
            return snapshot
        }
        disk.terms = .init(value: terms, modifiedAt: cacheVersion(termsDate))
        for term in terms.terms {
            guard !Task.isCancelled else { return CloudTimetable(customCourses: customCourses) }
            guard let schedule = await cache.read(CachedSchedule.self, key: "timetable.schedule", query: term.id),
                  let date = await cache.modificationDate(key: "timetable.schedule", query: term.id) else { continue }
            disk.schedules[term.id] = .init(value: schedule, modifiedAt: cacheVersion(date))
        }
        let latestState = await cache.state()
        guard latestState == state, !Task.isCancelled else {
            cloudSnapshotCache = nil
            return CloudTimetable(customCourses: customCourses)
        }
        cloudSnapshotCache = (latestState, customCourses, disk)
        var snapshot = disk
        snapshot.customCourses = customCourses
        return snapshot
    }

    func applyCloudSnapshot(_ cloud: CloudTimetable) async throws {
        guard let cache else { return }
        let local = await cloudSnapshot()
        let merged = local.merging(cloud: cloud)
        let currentTermID = selectedTerm?.id
        let previousWeek = week
        if merged.customCourses != customCourses {
            try saveCustomCourses(merged.customCourses)
        }
        cloudSnapshotCache = nil
        let termsChanged = merged.terms != local.terms
        if termsChanged, let terms = merged.terms {
            await cache.write(terms.value, key: "timetable.terms", query: true, modifiedAt: terms.modifiedAt)
            termList = terms.value
        }
        for (termID, schedule) in merged.schedules where schedule != local.schedules[termID] {
            guard termID == schedule.value.timetable.term.id else { continue }
            await cache.write(schedule.value, key: "timetable.schedule", query: termID, modifiedAt: schedule.modifiedAt)
        }
        if termsChanged || selectedTerm.map({ merged.schedules[$0.id] != local.schedules[$0.id] }) == true {
            await showCachedSchedule()
            if currentTermID == selectedTerm?.id { week = min(previousWeek, weekCount) }
        }
        week = min(week, weekCount)
    }

    private func cacheVersion(_ date: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate * 1_000).rounded() / 1_000)
    }

    var weekCount: Int {
        max(calendar?.totalWeeks ?? 1, visibleTimetable?.meetings.flatMap(\.weeks).max() ?? 1)
    }

    func currentWeek(at date: Date) -> Int? {
        guard let today = try? AcademicDate(date: date), let calendar else { return nil }
        return try? calendar.week(containing: today)
    }

    var isCurrentTerm: Bool {
        guard let selectedTerm else { return false }
        return selectedTerm.id == termList?.selectedTermID
    }

    var weeklyMeetings: [CourseMeeting] {
        visibleTimetable?.meetings(inWeek: week) ?? []
    }

    func date(on weekday: Weekday) -> AcademicDate? {
        try? calendar?.date(inWeek: week, on: weekday)
    }

    func choose(_ term: AcademicTerm) {
        guard selectedTerm?.id != term.id else { return }
        // Invalidate the in-flight load for the previous term: its results must not land.
        requestID = nil
        problem = nil
        lastFetchedTermID = nil
        chosenTermID = term.id
        selectionVersion = UUID()
        let version = selectionVersion
        Task {
            await showCachedSchedule(expectedVersion: version)
            // The view's `.task(id:)` may already have fired while the old load was still
            // running; start the fetch for the newly chosen term here so it is never skipped.
            guard selectionVersion == version else { return }
            await load()
        }
    }

    /// Bumped on every term switch so a cached read or cloud apply that started for an
    /// earlier selection cannot overwrite the one the user is looking at now.
    private var selectionVersion = UUID()

    private func restoreCachedTerms() async {
        guard let cache,
              let terms = await cache.read(AcademicTermList.self, key: "timetable.terms", query: true),
              !Task.isCancelled else { return }
        guard termList == nil else { return }
        termList = terms
        didFetchTerms = true
        await showCachedSchedule()
    }

    private func showCachedSchedule(expectedVersion: UUID? = nil) async {
        guard let term = selectedTerm else {
            timetable = nil
            calendar = nil
            week = 1
            return
        }
        let cached = await cache?.read(CachedSchedule.self, key: "timetable.schedule", query: term.id)
        // The read suspended; the user may have moved to another term in the meantime.
        guard !Task.isCancelled, expectedVersion == nil || selectionVersion == expectedVersion,
              selectedTerm?.id == term.id else { return }
        guard let cached, cached.timetable.term.id == term.id else {
            timetable = nil
            calendar = nil
            lastFetchedTermID = nil
            week = 1
            return
        }
        timetable = cached.timetable
        calendar = isCurrentTerm ? cached.calendar : nil
        week = currentWeek(at: clock(.now)) ?? cached.timetable.meetings.flatMap(\.weeks).min() ?? 1
    }

    func load(refresh: Bool = false) async {
        guard !Task.isCancelled, !isLoading else { return }
        if !refresh && problem == nil && didFetchTerms && lastFetchedTermID == selectedTerm?.id { return }

        if refresh { retryFailedRecovery() }

        let id = UUID()
        // Captured before any request. A clear during the load makes this stale and the
        // writes below are refused inside the cache actor.
        let cacheToken = await cache?.state()
        var didUpdateCache = false
        requestID = id
        problem = nil
        defer {
            if requestID == id { requestID = nil }
            if didUpdateCache { onLocalChange() }
        }

        do {
            var refreshProblem: Problem?
            if !didFetchTerms || refresh {
                let previousTerm = selectedTerm?.id
                let wasCurrentTerm = isCurrentTerm
                do {
                    let list = try await fetchTerms()
                    guard requestID == id, !Task.isCancelled else { return }
                    termList = list
                    didFetchTerms = true
                    if await cache?.write(list, key: "timetable.terms", query: true, expected: cacheToken) == true {
                        didUpdateCache = true
                    }
                    if previousTerm != selectedTerm?.id || wasCurrentTerm != isCurrentTerm {
                        await showCachedSchedule()
                    }
                } catch WUSTLoginClientError.notAuthenticated {
                    throw WUSTLoginClientError.notAuthenticated
                } catch is SecondaryVerificationRequired {
                    return
                } catch {
                    guard selectedTerm != nil, !(error is CancellationError),
                          requestID == id, !Task.isCancelled else { throw error }
                    if case WUSTLoginClientError.teachingSessionUnavailable = error {
                        refreshProblem = .teachingUnavailable
                    } else {
                        refreshProblem = .unavailable
                    }
                }
            }
            guard let term = selectedTerm else { return }

            let weekBeforeFetch = week
            let result = try await fetchTimetable(term)
            guard requestID == id, !Task.isCancelled else { return }

            // The calendar endpoint is date-based and cannot be scoped to a different term.
            let isSameTerm = timetable?.term.id == term.id
            var updatedCalendar = isCurrentTerm && isSameTerm ? calendar : nil
            if isCurrentTerm {
                do {
                    updatedCalendar = try await fetchCalendar()
                } catch WUSTLoginClientError.notAuthenticated {
                    refreshProblem = .signInRequired
                } catch is SecondaryVerificationRequired {
                    // Keep the cached calendar until the user refreshes.
                } catch {
                    if updatedCalendar == nil {
                        if case WUSTLoginClientError.teachingSessionUnavailable = error {
                            refreshProblem = .teachingUnavailable
                        } else {
                            refreshProblem = .unavailable
                        }
                    }
                }
            }
            guard requestID == id, !Task.isCancelled else { return }

            let now = clock(.now)
            let hadCurrentWeek = currentWeek(at: now) != nil
            timetable = result
            calendar = updatedCalendar
            problem = refreshProblem
            lastFetchedTermID = term.id
            if await cache?.write(CachedSchedule(timetable: result, calendar: updatedCalendar),
                                  key: "timetable.schedule", query: term.id, expected: cacheToken) == true {
                didUpdateCache = true
            }
            let currentWeek = currentWeek(at: now)
            if !isSameTerm {
                week = currentWeek ?? result.meetings.flatMap(\.weeks).min() ?? 1
            } else if week == weekBeforeFetch, !hadCurrentWeek, let currentWeek {
                week = currentWeek
            } else {
                week = min(week, weekCount)
            }
        } catch is SecondaryVerificationRequired {
            return
        } catch {
            guard requestID == id, !Task.isCancelled, !(error is CancellationError) else { return }
            if case WUSTLoginClientError.notAuthenticated = error {
                problem = .signInRequired
            } else if case WUSTLoginClientError.teachingSessionUnavailable = error {
                problem = .teachingUnavailable
            } else {
                problem = .unavailable
            }
        }
    }
}
