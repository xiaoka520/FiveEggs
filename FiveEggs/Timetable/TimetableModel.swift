import Foundation
import Observation
import OSLog
import WUSTFoundation

@Observable
final class TimetableModel {
    private let fetchTerms: () async throws -> AcademicTermList
    private let fetchTimetable: (AcademicTerm) async throws -> Timetable
    private let recheckFullTerm: ((AcademicTerm) async throws -> Timetable)?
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
    private var lastScheduleRead: Date?
    // The portal may offer a future term while its date-based calendar still describes this one.
    private var portalTermID: String?
    private var previousCalendarStart: AcademicDate?
    private var lastFetchedTermID: String?
    private(set) var calendar: TeachingCalendar?
    private(set) var problem: Problem?
    private(set) var loadInterrupted = false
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
        case let failure as WUSTFailure:
            switch failure.code {
            case .expired: return .signInRequired
            case .teachingUnavailable, .maintenance: return .teachingUnavailable
            case .input, .inconsistent: return .queryMismatch
            default:
                if failure.category == .network { return .network }
                return failure.category == .data ? .unreadable : .unavailable
            }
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
        recheckFullTerm: ((AcademicTerm) async throws -> Timetable)? = nil,
        retryFailedRecovery: @escaping () -> Void = {},
        cache: CampusCache? = nil,
        onLocalChange: @escaping () -> Void = {},
        clock: @escaping (Date) -> Date = { $0 }
    ) {
        self.fetchTerms = fetchTerms
        self.fetchTimetable = fetchTimetable
        self.fetchCalendar = fetchCalendar
        self.recheckFullTerm = recheckFullTerm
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

    // Scope diagnostics to the WF read. Account recovery and interactive challenges
    // stay outside the error mapper and retain their existing control flow.
    static func diagnosedRead<Value: Sendable>(_ stage: StaticString,
                                              _ read: () async throws -> Value) async throws -> Value {
        try await WUSTOperation.timetable.perform(diagnostics: { event in
            guard event.status != nil || event.failure != nil else { return }
            AppDebug.log("timetable.\(stage) id=\(event.id.uuidString.prefix(8)) ms=\(event.elapsedMilliseconds) status=\(event.status ?? 0) code=\(event.failure?.code.rawValue ?? "ok") retries=\(event.retryCount)")
        }, read)
    }

    convenience init(session: CampusSession, onLocalChange: @escaping () -> Void = {}) {
        self.init(
            fetchTerms: {
                try await session.request(replay: .readOnly) { client in
                    try await Self.diagnosedRead("terms") { try await client.fetchAcademicTerms() }
                }
            },
            fetchTimetable: { term in
                try await session.request(replay: .readOnly) { client in
                    try await Self.diagnosedRead("schedule") { try await client.fetchTimetable(term: term) }
                }
            },
            fetchCalendar: {
                try await session.request(replay: .readOnly) { client in
                    try await Self.diagnosedRead("calendar") { try await client.fetchTeachingCalendar() }
                }
            },
            recheckFullTerm: { term in
                try await session.request(replay: .existingOnly) { client in
                    // WF verifies term, unfiltered week, template and all seven weekday columns.
                    try await Self.diagnosedRead("confirmSchedule") { try await client.fetchTimetable(term: term) }
                }
            },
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

    // Read observed inputs before checking the cache so that even a hit keeps
    // SwiftUI subscribed to replacements and custom edits for the visible term.
    private struct VisibleTerm {
        let term: AcademicTerm
        let imported: Timetable?
        let custom: [String: CloudTimetable.CustomCourse]?
        let value: Timetable?
        let lastWeek: Int
        let order: [String: Int]
    }
    @ObservationIgnored private var lastVisibleTerm: VisibleTerm?

    private var visibleTerm: VisibleTerm? {
        guard let term = selectedTerm else { return nil }
        let imported = timetable?.term.id == term.id ? timetable : nil
        let entries = customCourses[term.id]
        if let lastVisibleTerm, lastVisibleTerm.term == term, lastVisibleTerm.imported == imported,
           lastVisibleTerm.custom == entries { return lastVisibleTerm }
        let custom = customMeetings(termID: term.id)
        let meetings = (imported?.meetings ?? []) + custom
        let value = imported == nil && meetings.isEmpty ? nil : Timetable(term: term, meetings: meetings)
        let updated = VisibleTerm(term: term, imported: imported, custom: entries, value: value,
                                  lastWeek: meetings.lazy.flatMap(\.weeks).max() ?? 1,
                                  order: CourseTint.order(for: meetings.map(\.name)))
        lastVisibleTerm = updated
        return updated
    }

    var visibleTimetable: Timetable? { visibleTerm?.value }
    var courseOrder: [String: Int] { visibleTerm?.order ?? [:] }

    func waitForCachedTimetable() async {
        await cacheRestoreTask?.value
    }

    func currentSchedule() async -> (term: String, schedule: WatchSnapshot.Schedule, meetings: [CourseMeeting])? {
        await cacheRestoreTask?.value
        guard let termID = termList?.selectedTermID else { return nil }
        // A complete in-memory pair already has priority over both fields on disk.
        let needsDisk = timetable?.term.id != termID || !isCurrentTerm || calendar == nil
        let cached = needsDisk ? await store.schedule(termID) : nil
        let current = timetable?.term.id == termID ? timetable : cached?.timetable
        let teachingCalendar = (isCurrentTerm ? calendar : nil) ?? cached?.calendar
        guard let teachingCalendar, let current, termList?.selectedTermID == termID,
              current.term.id == termID else { return nil }
        let campus = UserDefaults.standard.string(forKey: TimetableCampus.storageKey)
            .flatMap(TimetableCampus.init(rawValue:)) ?? .huangjiahu
        let meetings = current.meetings + customMeetings(termID: termID)
        guard let result = WatchScheduleBuilder.build(meetings: meetings, calendar: teachingCalendar, campus: campus)
        else { return nil }
        return (termID, result.schedule, result.meetings)
    }

    var watchCustomCourseCount: Int {
        guard let term = termList?.selectedTermID else { return 0 }
        return customMeetings(termID: term).reduce(0) { $0 + max(1, TimetableCampus.runs($1.sections).count) }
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
        loadInterrupted = false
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
        max(calendar?.totalWeeks ?? 1, visibleTerm?.lastWeek ?? 1)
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
        let interval = AppDebug.performance.beginInterval("RestoreTimetable", id: AppDebug.performance.makeSignpostID())
        defer { AppDebug.performance.endInterval("RestoreTimetable", interval) }
        let token = await cache.state()
        guard let terms = await store.terms(),
              await cache.state().generation == token.generation, !Task.isCancelled else { return }
        guard termList == nil else { return }
        replaceTerms(terms)
        await showCachedSchedule(expectedVersion: selectionVersion, expectedCache: token)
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
        AppDebug.performance.emitEvent("CachedScheduleApplied")
    }

    func load(refresh: Bool = false) async {
        await load(refresh: refresh, automaticCompanion: false)
    }

    func refreshForCompanion(manual: Bool) async {
        await load(refresh: manual, automaticCompanion: !manual)
    }

    private func load(refresh: Bool, automaticCompanion: Bool) async {
        await cacheRestoreTask?.value
        guard !Task.isCancelled, !isLoading else { return }
        let today = try? AcademicDate(date: clock(.now))
        let newDay = lastLoadDay != today
        if !refresh && !newDay && problem == nil && didFetchTerms && lastFetchedTermID == selectedTerm?.id {
            // The visible timetable may already have completed while the Watch read its cache.
            if !automaticCompanion { return }
            if let lastScheduleRead, (0..<900).contains(clock(.now).timeIntervalSince(lastScheduleRead)) { return }
        }

        if refresh { retryFailedRecovery() }

        let id = UUID()
        var version = selectionVersion
        var trace = AppDebug.Trace("timetable.load manual=\(refresh)", id: id)
        defer { trace?.finish() }
        // Log stable codes without parsed course content.
        func report(_ stage: StaticString, _ error: Error) {
            guard AppDebug.enabled else { return }
            let reason = WUSTOperation.timetable.failure(for: error).code.rawValue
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
        loadInterrupted = false
        defer {
            if requestID == id {
                requestID = nil
                loadInterrupted = problem == nil && timetable == nil && (termList == nil || selectedTerm != nil)
            }
            if didUpdateCache { onLocalChange() }
        }

        let cacheToken = await cache?.state()
        guard requestID == id, selectionVersion == version, !Task.isCancelled else { return }

        do {
            var refreshProblem: Problem?
            if !didFetchTerms || refresh || automaticCompanion || newDay {
                do {
                    AppDebug.performance.emitEvent("TermsQueryStarted")
                    let incoming = try await fetchTerms()
                    guard !incoming.terms.isEmpty else { throw TimetableError.invalidTableStructure }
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
                } catch where WUSTOperation.login.failure(for: error).code == .expired {
                    #if DEBUG
                    LoginDiagnostics.record("timetable terms require sign-in")
                    #endif
                    throw WUSTLoginClientError.notAuthenticated
                } catch is SecondaryVerificationRequired {
                    trace?.result("verificationRequired")
                    return
                } catch {
                    guard selectedTerm != nil, !campusReadCancelled(error),
                          requestID == id, !Task.isCancelled else { throw error }
                    report("terms", error)
                    refreshProblem = Self.loadProblem(error)
                }
            }
            guard let term = selectedTerm else { return }
            if AppDebug.enabled {
                let cached = timetable?.term.id == term.id
                AppDebug.log("[\(id.uuidString.prefix(8))] timetable.schedule cached=\(cached) portalMatch=\(portalTermID == term.id)")
            }
            func stillSelected() -> Bool {
                requestID == id && selectionVersion == version && selectedTerm?.id == term.id && !Task.isCancelled
            }
            stage = "schedule"
            let weekBeforeFetch = week
            let result: Timetable
            do {
                result = try await AcademicResult.confirm(hasRows: { value in
                    guard value.term.id == term.id else { throw TimetableError.selectionNotReflected }
                    return !value.meetings.isEmpty
                }, previouslyPopulated: {
                    // A failed term lookup cannot establish the scope of an empty response.
                    guard refreshProblem == nil, didFetchTerms else { throw TimetableError.invalidTableStructure }
                    if timetable?.term.id == term.id, timetable?.meetings.isEmpty == false { return true }
                    let saved = await store.schedule(term.id)
                    return saved?.timetable.term.id == term.id && saved?.timetable.meetings.isEmpty == false
                }) { confirming in
                    guard stillSelected() else { throw CancellationError() }
                    guard confirming else { return try await readSchedule(term, stage: stage) }
                    if let cacheToken, await cache?.state().generation != cacheToken.generation { throw CancellationError() }
                    guard stillSelected() else { throw CancellationError() }
                    stage = "confirmSchedule"
                    if let recheckFullTerm {
                        let checked = try await recheckFullTerm(term)
                        if let cacheToken, await cache?.state().generation != cacheToken.generation { throw CancellationError() }
                        return checked
                    }
                    let unverified = try await readSchedule(term, stage: stage)
                    guard !unverified.meetings.isEmpty else { throw TimetableError.invalidTableStructure }
                    return unverified
                }
            } catch where WUSTOperation.login.failure(for: error).code == .expired {
                #if DEBUG
                LoginDiagnostics.record("timetable schedule requires sign-in")
                #endif
                throw WUSTLoginClientError.notAuthenticated
            }
            guard stillSelected() else { return }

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
                } catch where WUSTOperation.login.failure(for: error).code == .expired {
                    #if DEBUG
                    LoginDiagnostics.record("timetable calendar requires sign-in")
                    #endif
                    refreshProblem = .signInRequired
                } catch is SecondaryVerificationRequired {
                    // Keep the cached calendar until the user refreshes.
                } catch where campusReadCancelled(error) {
                    // A cancelled optional calendar lookup is not a schedule failure.
                    if Task.isCancelled { return }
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
            lastScheduleRead = now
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
            guard requestID == id, !Task.isCancelled, !campusReadCancelled(error) else {
                trace?.result("cancelled")
                return
            }
            trace?.failure(error)
            #if DEBUG
            LoginDiagnostics.record("timetable load failed manual=\(refresh) \(LoginDiagnostics.failure(error))")
            #endif
            report(stage, error)
            problem = Self.loadProblem(error)
        }
    }
}
