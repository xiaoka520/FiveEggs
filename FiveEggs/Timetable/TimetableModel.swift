import Foundation
import Observation
import WUSTFoundation

@Observable
final class TimetableModel {
    private let fetchTerms: () async throws -> AcademicTermList
    private let fetchTimetable: (AcademicTerm) async throws -> Timetable
    private let fetchCalendar: () async throws -> TeachingCalendar
    private let retryFailedRecovery: () -> Void
    private let store: TimetableStore
    private var cache: CampusCache? { store.cache }
    private let courseStore: CustomCourseStore
    private let onLocalChange: () -> Void
    private var customCourses: CloudTimetable.CustomCourses
    private let legacyCustomCourses: [String: CloudTimetable.Version<[CourseMeeting]>]

    let clock: (Date) -> Date

    private var termList: AcademicTermList?
    private var timetable: Timetable?
    private var requestID: UUID?
    private var didFetchTerms = false
    private var lastLoadDay: AcademicDate?
    // The portal may offer a future term while its date-based calendar still describes this one.
    private var portalTermID: String?
    private var previousCalendarStart: AcademicDate?
    private var lastFetchedTermID: String?
    private(set) var calendar: TeachingCalendar?
    private(set) var problem: Problem?
    private(set) var chosenTermID: String?
    // Only the visible timetable should start network work after a cloud-only term change.
    private(set) var loadTrigger = UUID()
    var week = 1

    enum Problem {
        case unavailable, network, queryMismatch, unreadable
        /// WF confirmed school SSO, but the teaching system is in maintenance. Cached data
        /// stays visible and no re-login is requested.
        case teachingUnavailable
        case signInRequired
    }

    private static func loadProblem(_ error: Error) -> Problem {
        switch error {
        case WUSTLoginClientError.notAuthenticated, TimetableError.authenticationRequired:
            return .signInRequired
        case WUSTLoginClientError.teachingSessionUnavailable:
            return .teachingUnavailable
        case TimetableError.invalidTerm, TimetableError.selectionNotReflected:
            return .queryMismatch
        case TimetableError.invalidNumberList, TimetableError.invalidTimeFormat,
             TimetableError.missingCourseName, TimetableError.missingCourseTime,
             TimetableError.tableNotFound, TimetableError.invalidTableStructure,
             TimetableError.formNotFound, TimetableError.unsupportedForm, TimetableError.invalidEncoding:
            return .unreadable
        case is URLError:
            return .network
        default:
            return .unavailable
        }
    }

    private typealias CachedSchedule = CloudTimetable.Schedule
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
        store = TimetableStore(cache: cache)
        self.onLocalChange = onLocalChange
        let key = cache.map { "timetable.customCourses.\($0.studentID)" }
        let courses = CustomCourseStore(key: key)
        courseStore = courses
        let stored = courses.read()
        legacyCustomCourses = stored.legacy
        customCourses = stored.entries
        self.clock = clock
        if cache != nil {
            cacheRestoreTask = Task { [weak self] in
                await self?.restoreCachedTerms()
            }
        }
    }

    convenience init(session: CampusSession, onLocalChange: @escaping () -> Void = {}) {
        self.init(
            fetchTerms: { try await session.request(replay: .readOnly) { try await $0.fetchAcademicTerms() } },
            fetchTimetable: { term in try await session.request(replay: .readOnly) { try await $0.fetchTimetable(term: term) } },
            fetchCalendar: { try await session.request(replay: .readOnly) { try await $0.fetchTeachingCalendar() } },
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
        let custom = customMeetings(termID: term.id)
        guard imported != nil || !custom.isEmpty else { return nil }
        return Timetable(term: term, meetings: (imported?.meetings ?? []) + custom)
    }

    func companionSchedule() async -> WatchSnapshot.Schedule? {
        await currentSchedule()?.schedule
    }

    func currentSchedule() async -> (term: String, schedule: WatchSnapshot.Schedule, meetings: [CourseMeeting])? {
        await cacheRestoreTask?.value
        guard let termID = termList?.selectedTermID else { return nil }
        let cached = await store.schedule(termID)
        let current = timetable?.term.id == termID ? timetable : cached?.timetable
        let teachingCalendar = (isCurrentTerm ? calendar : nil) ?? cached?.calendar
        guard let teachingCalendar, let current, termList?.selectedTermID == termID,
              current.term.id == termID else { return nil }
        let campus = UserDefaults.standard.string(forKey: TimetableCampus.storageKey)
            .flatMap(TimetableCampus.init(rawValue:)) ?? .huangjiahu
        let meetings = current.meetings + customMeetings(termID: termID)
        guard let schedule = WatchScheduleBuilder.make(meetings: meetings, calendar: teachingCalendar, campus: campus)
        else { return nil }
        return (termID, schedule, meetings)
    }

    private func customMeetings(termID: String) -> [CourseMeeting] {
        guard let entries = customCourses[termID] else { return [] }
        return entries.sorted {
            $0.value.position == $1.value.position ? $0.key < $1.key : $0.value.position < $1.value.position
        }.compactMap { $0.value.meeting }
    }

    func addCustomCourse(_ meeting: CourseMeeting, termID: String) throws {
        let position = customCourses[termID]?.count ?? 0
        try updateCustomCourse(id: UUID().uuidString, termID: termID,
                               entry: .init(meeting: meeting, position: position, modifiedAt: .now))
    }

    func updateCustomCourse(_ original: CourseMeeting, to meeting: CourseMeeting, termID: String) throws {
        guard let (id, entry) = customCourses[termID]?.first(where: { $0.value.meeting == original }) else {
            throw CustomCourseError.missing
        }
        try updateCustomCourse(id: id, termID: termID, entry: changedCourse(entry, meeting: meeting))
    }

    private enum CustomCourseError: Error { case missing }

    func isCustomCourse(_ meeting: CourseMeeting) -> Bool {
        guard let term = selectedTerm else { return false }
        return customMeetings(termID: term.id).contains(meeting)
    }

    func removeCustomCourse(_ meeting: CourseMeeting) throws {
        guard let term = selectedTerm,
              let (id, entry) = customCourses[term.id]?.first(where: { $0.value.meeting == meeting }) else { return }
        try updateCustomCourse(id: id, termID: term.id, entry: changedCourse(entry, meeting: nil))
    }

    private func changedCourse(_ entry: CloudTimetable.CustomCourse, meeting: CourseMeeting?) -> CloudTimetable.CustomCourse {
        .init(meeting: meeting, position: entry.position,
              modifiedAt: max(.now, entry.modifiedAt.addingTimeInterval(0.001)))
    }

    private func updateCustomCourse(id: String, termID: String, entry: CloudTimetable.CustomCourse) throws {
        var updated = customCourses
        updated[termID, default: [:]][id] = entry
        try saveCustomCourses(updated)
        week = min(week, weekCount)
        onLocalChange()
    }

    private func saveCustomCourses(_ updated: CloudTimetable.CustomCourses) throws {
        try courseStore.save(.init(entries: updated, legacy: legacyCustomCourses))
        customCourses = updated
    }

    func customCourseSnapshot() -> CloudTimetable.CustomCourses { customCourses }

    func legacyCourseSnapshot() -> [String: CloudTimetable.Version<[CourseMeeting]>] { legacyCustomCourses }

    func applyCustomCourseSnapshot(_ cloud: CloudTimetable) throws {
        guard let updated = cloud.courseEntries else { return }
        if updated != customCourses { try saveCustomCourses(updated) }
        week = min(week, weekCount)
    }

    func cloudSnapshot() async -> CloudTimetable { await store.cloudSnapshot() }

    func reloadClearedCache(expected: CampusCache.State) async {
        await reloadClearedCache(expected: expected, checkActive: {})
    }

    func reloadClearedCache(expected: CampusCache.State, checkActive: () throws -> Void) async rethrows {
        guard let cache, await cache.state().generation == expected.generation else { return }
        try checkActive()
        invalidateSelection()
        store.invalidate()
        cacheRestoreTask?.cancel()
        termList = nil
        portalTermID = nil
        previousCalendarStart = nil
        lastLoadDay = nil
        didFetchTerms = false
    }

    func applyCloudSnapshot(
        _ cloud: CloudTimetable, expected: CampusCache.State, checkActive: () throws -> Void
    ) async throws {
        guard cache != nil else { return }
        let previousWeek = week
        let previousSelection = selectionVersion
        var version = previousSelection
        try await store.apply(cloud, expected: expected, checkActive: checkActive) { terms in
            if replaceTerms(retainingActiveTerm(terms)) { version = selectionVersion }
        }
        guard version == selectionVersion, requestID == nil else { return }
        try await showCachedSchedule(expectedVersion: version, expectedCache: expected, checkActive: checkActive)
        try checkActive()
        guard version == selectionVersion, requestID == nil else { return }
        if previousSelection == version {
            week = min(previousWeek, weekCount)
        } else if timetable == nil, selectedTerm != nil {
            loadTrigger = UUID()
        }
    }

    private func invalidateSelection(keeping request: UUID? = nil) {
        requestID = request
        selectionVersion = UUID()
        problem = nil
        lastFetchedTermID = nil
        timetable = nil
        calendar = nil
        week = 1
    }

    // Only advance one semester. The portal can list several future years in either order.
    private static func successor(of id: String) -> String? {
        let parts = id.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, let year = Int(parts[0]),
              Int(parts[1]) == year + 1 else { return nil }
        switch parts[2] {
        case "1": return "\(year)-\(year + 1)-2"
        case "2": return "\(year + 1)-\(year + 2)-1"
        default: return nil
        }
    }

    private func retainingActiveTerm(_ list: AcademicTermList) -> AcademicTermList {
        guard let active = termList?.selectedTermID, list.terms.contains(where: { $0.id == active }) else {
            if list.selectedTermID == nil, list.terms.count == 1 {
                return AcademicTermList(terms: list.terms, selectedTermID: list.terms.first?.id)
            }
            return list
        }
        if let proposed = list.selectedTermID, Self.successor(of: active) != proposed,
           Self.successor(of: proposed) != active { return list }
        return AcademicTermList(terms: list.terms, selectedTermID: active)
    }

    private func nextTerm(after schedule: Timetable, calendar: TeachingCalendar?, today: AcademicDate?) -> AcademicTerm? {
        guard isCurrentTerm, let calendar, let today,
              let id = Self.successor(of: schedule.term.id),
              let next = terms.first(where: { $0.id == id }) else { return nil }
        let meetings = schedule.meetings + customMeetings(termID: schedule.term.id)
        var last: AcademicDate?
        for meeting in meetings where !meeting.sections.isEmpty {
            guard let week = meeting.weeks.max(),
                  let date = try? calendar.date(inWeek: week, on: meeting.weekday) else { return nil }
            last = max(last ?? date, date)
        }
        guard let last, today > last else { return nil }
        return next
    }

    @discardableResult
    private func replaceTerms(_ list: AcademicTermList, keeping request: UUID? = nil) -> Bool {
        let previous = selectedTerm?.id
        let current = isCurrentTerm
        termList = list
        guard previous != selectedTerm?.id || current != isCurrentTerm else { return false }
        invalidateSelection(keeping: request)
        return true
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
        chosenTermID = term.id
        invalidateSelection()
        loadTrigger = UUID()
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
        guard let cache else { return }
        let token = await cache.state()
        guard let terms = await store.terms(),
              await cache.state().generation == token.generation, !Task.isCancelled else { return }
        guard termList == nil else { return }
        replaceTerms(terms)
        await showCachedSchedule()
    }

    private func showCachedSchedule(expectedVersion: UUID? = nil, expectedCache: CampusCache.State? = nil) async {
        await showCachedSchedule(expectedVersion: expectedVersion, expectedCache: expectedCache, checkActive: {})
    }

    private func showCachedSchedule(expectedVersion: UUID?, expectedCache: CampusCache.State?,
                                    checkActive: () throws -> Void) async rethrows {
        let version = expectedVersion ?? selectionVersion
        var token = expectedCache
        if token == nil { token = await cache?.state() }
        try checkActive()
        guard !Task.isCancelled, selectionVersion == version else { return }
        guard let term = selectedTerm else {
            timetable = nil
            calendar = nil
            week = 1
            return
        }
        let cached = await store.schedule(term.id)
        // The read suspended; the user may have moved to another term in the meantime.
        if let token, await cache?.state().generation != token.generation { return }
        try checkActive()
        guard !Task.isCancelled, selectionVersion == version, selectedTerm?.id == term.id else { return }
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
        await cacheRestoreTask?.value
        guard !Task.isCancelled, !isLoading else { return }
        let today = try? AcademicDate(date: clock(.now))
        let newDay = lastLoadDay != today
        if !refresh && !newDay && problem == nil && didFetchTerms && lastFetchedTermID == selectedTerm?.id { return }

        if refresh { retryFailedRecovery() }

        let id = UUID()
        var version = selectionVersion
        var trace = AppDebug.Trace("timetable.load manual=\(refresh)", id: id)
        defer { trace?.finish() }
        // Only report fixed stages and WF's timetable error cases (the only payload is HTTP status).
        func report(_ stage: StaticString, _ error: Error) {
            guard AppDebug.enabled else { return }
            let reason = (error as? TimetableError).map { String(describing: $0) } ?? String(describing: type(of: error))
            AppDebug.log("[\(id.uuidString.prefix(8))] timetable.\(stage) failed reason=\(reason)")
        }
        func readSchedule(_ term: AcademicTerm, stage: StaticString) async throws -> Timetable {
            guard AppDebug.enabled else { return try await fetchTimetable(term) }
            return try await TimetableTimeDiagnostic.$report.withValue({ field, reason in
                AppDebug.log("[\(id.uuidString.prefix(8))] timetable.\(stage).time field=\(field.rawValue) reason=\(reason.rawValue)")
            }) {
                try await fetchTimetable(term)
            }
        }
        var stage: StaticString = "terms"
        var didUpdateCache = false
        requestID = id
        problem = nil
        defer {
            if requestID == id { requestID = nil }
            if didUpdateCache { onLocalChange() }
        }

        let cacheToken = await cache?.state()
        guard requestID == id, selectionVersion == version, !Task.isCancelled else { return }

        do {
            var refreshProblem: Problem?
            if !didFetchTerms || refresh || newDay {
                do {
                    let incoming = try await fetchTerms()
                    if let cacheToken, await cache?.state().generation != cacheToken.generation { return }
                    guard requestID == id, !Task.isCancelled else { return }
                    let list = retainingActiveTerm(incoming)
                    portalTermID = incoming.selectedTermID ?? list.selectedTermID
                    let changed = replaceTerms(list, keeping: id)
                    version = selectionVersion
                    didFetchTerms = true
                    if await store.save(list, expected: cacheToken) {
                        didUpdateCache = true
                    }
                    if changed {
                        await showCachedSchedule(expectedVersion: version, expectedCache: cacheToken)
                    }
                    guard requestID == id, selectionVersion == version, !Task.isCancelled else { return }
                } catch WUSTLoginClientError.notAuthenticated {
                    #if DEBUG
                    LoginDiagnostics.record("timetable terms require sign-in")
                    #endif
                    throw WUSTLoginClientError.notAuthenticated
                } catch is SecondaryVerificationRequired {
                    trace?.result("verificationRequired")
                    return
                } catch {
                    guard selectedTerm != nil, !(error is CancellationError),
                          requestID == id, !Task.isCancelled else { throw error }
                    report("terms", error)
                    refreshProblem = Self.loadProblem(error)
                }
            }
            guard let term = selectedTerm else { return }
            if AppDebug.enabled {
                let semester = Self.successor(of: term.id) == nil ? "unknown" : term.id
                let cached = timetable?.term.id == term.id
                AppDebug.log("[\(id.uuidString.prefix(8))] timetable.schedule term=\(semester) cached=\(cached) portalMatch=\(portalTermID == term.id)")
            }
            func stillSelected() -> Bool {
                requestID == id && selectionVersion == version && selectedTerm?.id == term.id && !Task.isCancelled
            }
            stage = "schedule"
            let weekBeforeFetch = week
            let result: Timetable
            do {
                result = try await readSchedule(term, stage: stage)
            } catch WUSTLoginClientError.notAuthenticated {
                #if DEBUG
                LoginDiagnostics.record("timetable schedule requires sign-in")
                #endif
                throw WUSTLoginClientError.notAuthenticated
            }
            guard stillSelected() else { return }
            guard result.term.id == term.id else { throw TimetableError.selectionNotReflected }

            // The calendar endpoint is date-based and cannot be scoped to a different term.
            let isSameTerm = timetable?.term.id == term.id
            var updatedCalendar = isCurrentTerm && isSameTerm ? calendar : nil
            if isCurrentTerm && portalTermID == term.id {
                do {
                    let fetched = try await fetchCalendar()
                    if updatedCalendar == nil, previousCalendarStart == nil,
                       let previous = terms.first(where: { Self.successor(of: $0.id) == term.id }) {
                        let prior = await store.schedule(previous.id)
                        guard stillSelected() else { return }
                        previousCalendarStart = prior?.calendar?.firstMonday
                    }
                    if fetched.firstMonday != previousCalendarStart {
                        updatedCalendar = fetched
                    }
                } catch WUSTLoginClientError.notAuthenticated {
                    #if DEBUG
                    LoginDiagnostics.record("timetable calendar requires sign-in")
                    #endif
                    refreshProblem = .signInRequired
                } catch is SecondaryVerificationRequired {
                    // Keep the cached calendar until the user refreshes.
                } catch {
                    report("calendar", error)
                    if updatedCalendar == nil { refreshProblem = Self.loadProblem(error) }
                }
            }
            guard stillSelected() else { return }

            if let cacheToken, await cache?.state().generation != cacheToken.generation { return }
            guard stillSelected() else { return }
            let now = clock(.now)
            let hadCurrentWeek = currentWeek(at: now) != nil
            timetable = result
            calendar = updatedCalendar
            problem = refreshProblem
            trace?.result(refreshProblem == nil ? "success" : "partial")
            lastFetchedTermID = term.id
            lastLoadDay = today
            if await store.save(CachedSchedule(timetable: result, calendar: updatedCalendar), expected: cacheToken) {
                didUpdateCache = true
            }
            guard stillSelected() else { return }
            let currentWeek = currentWeek(at: now)
            if !isSameTerm {
                week = currentWeek ?? result.meetings.flatMap(\.weeks).min() ?? 1
            } else if week == weekBeforeFetch, !hadCurrentWeek, let currentWeek {
                week = currentWeek
            } else {
                week = min(week, weekCount)
            }

            guard refreshProblem == nil,
                  let next = nextTerm(after: result, calendar: updatedCalendar, today: today) else { return }
            stage = "nextTerm"
            let candidate: Timetable
            do {
                candidate = try await readSchedule(next, stage: stage)
            } catch where Self.loadProblem(error) == .unreadable || Self.loadProblem(error) == .queryMismatch {
                // The portal can list a semester before its timetable is available.
                report(stage, error)
                return
            }
            guard stillSelected(), candidate.term.id == next.id,
                  (candidate.meetings + customMeetings(termID: next.id)).contains(where: {
                      !$0.sections.isEmpty && $0.weeks.contains(where: { $0 > 0 })
                  }) else { return }

            // Never assign the previous semester's dates to early-published courses.
            var nextCalendar: TeachingCalendar?
            if portalTermID == next.id {
                let fetched = try? await fetchCalendar()
                if fetched?.firstMonday != updatedCalendar?.firstMonday { nextCalendar = fetched }
            }
            if let cacheToken, await cache?.state().generation != cacheToken.generation { return }
            guard stillSelected(), nextTerm(after: result, calendar: updatedCalendar, today: today)?.id == next.id else { return }
            let advanced = AcademicTermList(terms: terms, selectedTermID: next.id)
            previousCalendarStart = updatedCalendar?.firstMonday
            chosenTermID = nil
            replaceTerms(advanced, keeping: id)
            version = selectionVersion
            timetable = candidate
            calendar = nextCalendar
            lastFetchedTermID = next.id
            week = self.currentWeek(at: now) ?? visibleTimetable?.meetings.flatMap(\.weeks).filter { $0 > 0 }.min() ?? 1
            if await store.save(CachedSchedule(timetable: candidate, calendar: nextCalendar), expected: cacheToken),
               requestID == id, selectionVersion == version {
                didUpdateCache = true
                _ = await store.save(advanced, expected: cacheToken)
            }
        } catch is SecondaryVerificationRequired {
            trace?.result("verificationRequired")
            return
        } catch {
            trace?.failure(error)
            guard requestID == id, !Task.isCancelled, !(error is CancellationError) else { return }
            #if DEBUG
            LoginDiagnostics.record("timetable load failed manual=\(refresh) \(LoginDiagnostics.failure(error))")
            #endif
            report(stage, error)
            problem = Self.loadProblem(error)
        }
    }
}
