import Foundation
import SwiftUI
import Testing
import WUSTFoundation
@testable import FiveEggs

@MainActor
struct TermSelectionTests {
    @Test func onlyConfirmedPassesEarnCredits() {
        func row(_ score: String, _ credit: String, _ point: String? = nil) -> GradeEntry {
            GradeEntry(course: "样例", score: score, gradePoint: point, term: nil, fields: [("学分", credit)])
        }
        let pending = GradeSummary([row("缓考", "3"), row("审核中", "2"), row("—", "1"), row("NaN", "1")])
        #expect(pending.gpa == nil)
        #expect(pending.earnedCredits == nil)
        #expect(pending.failCount == 0)
        let result = GradeSummary([row("90", "3"), row("F", "1"), row("合格", "2"),
                                   row("82", "2", "3.0"), row("缓考", "4"), row("A", "inf")])
        #expect(result.gpa == 3)
        #expect(result.earnedCredits == 7)
        #expect(result.failCount == 1)
    }


    @Test func weekStripReusesOnlyMatchingLayouts() throws {
        let cache = TimetableWeekStrip.LayoutCache()
        let meetings = (0..<35).map { index in
            let start = (index / 7) * 2 + 1
            return CourseMeeting(name: "C\(index)", weekday: Weekday(rawValue: index % 7 + 1)!,
                                 weeks: Array(1...20), sections: [start, start + 1])
        }
        let clock = ContinuousClock()
        var fresh = Duration.zero
        var reused = Duration.zero
        for _ in 0..<5 {
            let sample = TimetableWeekStrip.LayoutCache()
            let start = clock.now
            let first = sample.layout(meetings: meetings, weekCount: 20, order: [:], scheme: .light)
            let middle = clock.now
            let next = sample.layout(meetings: meetings, weekCount: 20, order: [:], scheme: .light)
            fresh += middle - start
            reused += clock.now - middle
            #expect(first === next)
            #expect(first.pages.allSatisfy { $0.courseCount == 35 })
        }
        print("WeekStrip five layouts fresh=\(fresh) reused=\(reused)")
        let base = cache.layout(meetings: meetings, weekCount: 20, order: [:], scheme: .light)
        let dark = cache.layout(meetings: meetings, weekCount: 20, order: [:], scheme: .dark)
        #expect(base !== dark)
        let changed = cache.layout(meetings: meetings, weekCount: 20, order: ["C0": 1], scheme: .dark)
        #expect(changed !== dark)
        let short = cache.layout(meetings: meetings, weekCount: 10, order: ["C0": 1], scheme: .dark)
        #expect(short.pages.count == 10)
        let empty = cache.layout(meetings: [], weekCount: 10, order: ["C0": 1], scheme: .dark)
        #expect(empty.pages.allSatisfy { $0.courseCount == 0 })
        let monday = try AcademicDate(yyyyMMdd: "20260907")
        let term = try TeachingCalendar(referenceDate: monday, referenceWeek: 1, totalWeeks: 10)
        let dated = cache.layout(meetings: [], weekCount: 10, order: ["C0": 1], scheme: .dark, calendar: term)
        #expect(dated.pages.first?.start == monday)
        #expect(empty.pages.first?.start == nil)
    }

    @Test func changingRoomPreservesCourseBlock() throws {
        let first = CourseMeeting(name: "C语言程序设计", weekday: .tuesday, weeks: [17], sections: [7, 8], location: "在线课程")
        let next = CourseMeeting(name: first.name, weekday: .tuesday, weeks: [18], sections: [7, 8], location: "教一楼 201")
        let other = CourseMeeting(name: "英语", weekday: .tuesday, weeks: [19], sections: [7, 8])
        for showOthers in [false, true] {
            func block(_ week: Int) throws -> TimetableWeekGrid.Block {
                let meetings = [first, next, other].filter { showOthers || $0.weeks.contains(week) }
                return try #require(TimetableWeekGrid.columns(for: meetings, dayCount: 7, prioritizing: week)[1].first)
            }
            let before = try block(17)
            let after = try block(18)
            let different = try block(19)
            #expect(before.id == after.id)
            #expect(after.id != different.id)
            #expect(after.items.first?.meeting == next)
        }
    }

    @Test func otherWeeksOnlyFillUnoccupiedRows() {
        let odd = CourseMeeting(name: "单周", weekday: .monday, weeks: [1], sections: [1, 2])
        let even = CourseMeeting(name: "双周", weekday: .monday, weeks: [2], sections: [1, 2, 3, 4])
        let first = TimetableWeekGrid.columns(for: [even, odd], dayCount: 7, prioritizing: 1)[0]
        #expect(first.flatMap(\.items).map(\.meeting) == [odd, even])
        #expect(first.flatMap(\.items).map(\.sections) == [1...2, 3...4])
        let second = TimetableWeekGrid.columns(for: [odd, even], dayCount: 7, prioritizing: 2)[0]
        #expect(second.flatMap(\.items).map(\.meeting) == [even])
    }

    let a = AcademicTerm(id: "A", name: "A")
    let b = AcademicTerm(id: "B", name: "B")

    func list(_ term: AcademicTerm) -> AcademicTermList {
        AcademicTermList(terms: [a, b], selectedTermID: term.id)
    }

    func schedule(_ term: AcademicTerm) -> Timetable {
        Timetable(term: term, meetings: [
            CourseMeeting(name: term.name, weekday: .monday, weeks: [term.id == a.id ? 7 : 2], sections: [1])
        ])
    }

    @Test(arguments: [true, false])
    func lateResultCannotReplaceNewTerm(cloud: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CampusCache(studentID: UUID().uuidString, root: root)
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (gate, release) = AsyncStream<Void>.makeStream()
        let model = TimetableModel(fetchTerms: { list(a) }, fetchTimetable: { term in
            if term.id == a.id {
                signal.finish()
                for await _ in gate {}
            }
            return schedule(term)
        }, fetchCalendar: { throw CancellationError() }, cache: cache)
        let first = Task { await model.load() }
        defer { release.finish(); first.cancel() }
        for await _ in started {}
        if cloud {
            let date = Date.now.addingTimeInterval(60)
            let snapshot = CloudTimetable(terms: .init(value: list(b), modifiedAt: date),
                schedules: [b.id: .init(value: .init(timetable: schedule(b), calendar: nil), modifiedAt: date)])
            try await model.applyCloudSnapshot(snapshot, expected: await cache.state(), checkActive: {})
        } else {
            model.choose(b)
            for _ in 0..<200 {
                if model.visibleTimetable?.term.id == b.id && !model.isLoading { break }
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        release.finish()
        await first.value
        #expect(model.selectedTerm?.id == b.id)
        #expect(model.visibleTimetable?.term.id == b.id)
        #expect(model.week == 2)
        #expect(!model.isLoading)
    }

    @Test func automaticCompanionRefreshReusesRecentRead() async {
        var calls = 0
        var recoveries = 0
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let model = TimetableModel(fetchTerms: { calls += 1; return list(a) },
                                   fetchTimetable: { schedule($0) },
                                   fetchCalendar: { throw CancellationError() },
                                   retryFailedRecovery: { recoveries += 1 }, clock: { _ in now })
        await model.load()
        now.addTimeInterval(899)
        await model.refreshForCompanion(manual: false)
        #expect(calls == 1)
        now.addTimeInterval(1)
        await model.refreshForCompanion(manual: false)
        #expect(calls == 2)
        #expect(recoveries == 0)
        await model.refreshForCompanion(manual: true)
        #expect(calls == 3)
        #expect(recoveries == 1)
    }

    @Test func cloudTermsWithoutScheduleRequestVisibleReload() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CampusCache(studentID: UUID().uuidString, root: root)
        let model = TimetableModel(fetchTerms: { list(a) }, fetchTimetable: { schedule($0) },
                                   fetchCalendar: { throw CancellationError() }, cache: cache)
        await model.load()
        let initial = model.loadTrigger
        let cloud = CloudTimetable(terms: .init(value: list(b), modifiedAt: Date.now.addingTimeInterval(60)))
        try await model.applyCloudSnapshot(cloud, expected: await cache.state(), checkActive: {})
        #expect(initial != model.loadTrigger)
        await model.load()
        #expect(model.visibleTimetable?.term.id == b.id)
    }

    @Test(.timeLimit(.minutes(1)))
    func cachedWeeksWorkBeforeRefreshAndSurviveOfflineFailure() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CampusCache(studentID: UUID().uuidString, root: root)
        let store = TimetableStore(cache: cache)
        let calendar = try TeachingCalendar(referenceDate: AcademicDate(date: .now), referenceWeek: 6, totalWeeks: 20)
        let saved = CloudTimetable.Schedule(timetable: schedule(a), calendar: calendar)
        try #require(await store.save(list(a), expected: nil))
        try #require(await store.save(saved, expected: nil))
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (gate, release) = AsyncStream<Void>.makeStream()
        var queries = 0
        let model = TimetableModel(fetchTerms: {
            queries += 1
            signal.finish()
            for await _ in gate {}
            throw URLError(.notConnectedToInternet)
        }, fetchTimetable: { _ in throw URLError(.notConnectedToInternet) },
           fetchCalendar: { throw URLError(.notConnectedToInternet) }, cache: cache)
        let refresh = Task { await model.load() }
        defer { release.finish(); refresh.cancel() }
        for await _ in started {}
        #expect(model.isLoading && model.week == 6)
        #expect(model.weeklyMeetings.isEmpty)
        model.week = 7
        #expect(model.weeklyMeetings == saved.timetable.meetings)
        #expect(await model.currentSchedule()?.meetings == saved.timetable.meetings)
        await model.load()
        release.finish()
        await refresh.value
        #expect(queries == 1)
        #expect(!model.isLoading && model.problem == .network)
        #expect(model.week == 7 && model.weeklyMeetings == saved.timetable.meetings)
        #expect(await store.schedule(a.id)?.timetable.meetings == saved.timetable.meetings)
    }

    @Test(arguments: [true, false])
    func suddenEmptyNeedsValidatedFullTerm(verified: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CampusCache(studentID: UUID().uuidString, root: root)
        let store = TimetableStore(cache: cache)
        let saved = CloudTimetable.Schedule(timetable: schedule(a), calendar: nil)
        try #require(await store.save(list(a), expected: nil))
        try #require(await store.save(saved, expected: nil))
        let date = try #require(await cache.modificationDate(key: "timetable.schedule", query: a.id))
        var calls = 0
        func empty(_ term: AcademicTerm) async throws -> Timetable {
            calls += 1
            #expect(await store.schedule(a.id)?.timetable.meetings == saved.timetable.meetings)
            return Timetable(term: term, meetings: [])
        }
        var recheck: ((AcademicTerm) async throws -> Timetable)?
        if verified { recheck = { try await empty($0) } }
        let model = TimetableModel(fetchTerms: { list(a) }, fetchTimetable: { try await empty($0) },
                                   fetchCalendar: { throw CancellationError() }, recheckFullTerm: recheck, cache: cache)
        await model.load()
        #expect(calls == 2)
        #expect(!model.isLoading)
        #expect(model.visibleTimetable?.meetings.isEmpty == verified)
        #expect(await store.schedule(a.id)?.timetable.meetings.isEmpty == verified)
        if verified {
            #expect(model.problem == nil)
        } else {
            #expect(model.problem == .unreadable)
            #expect(await cache.modificationDate(key: "timetable.schedule", query: a.id) == date)
        }
    }

    @Test func emptyThenRecoveredAndEmptyDifferentTerm() async throws {
        var first = true
        var checks = 0
        let model = TimetableModel(fetchTerms: { list(a) }, fetchTimetable: { term in
            defer { first = false }
            return first ? schedule(term) : Timetable(term: term, meetings: [])
        }, fetchCalendar: { throw CancellationError() }, recheckFullTerm: { term in
            checks += 1
            return schedule(term)
        })
        await model.load()
        await model.load(refresh: true)
        #expect(model.visibleTimetable?.meetings == schedule(a).meetings)
        model.choose(b)
        for _ in 0..<100 {
            if model.visibleTimetable?.term == b && !model.isLoading { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.visibleTimetable?.term == b)
        #expect(model.visibleTimetable?.meetings.isEmpty == true)
        #expect(checks == 1)
    }

    @Test func clearedCacheRejectsLateConfirmation() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CampusCache(studentID: UUID().uuidString, root: root)
        let store = TimetableStore(cache: cache)
        try #require(await store.save(list(a), expected: nil))
        let old = CloudTimetable.Schedule(timetable: schedule(a), calendar: nil)
        try #require(await store.save(old, expected: nil))
        var confirmed = false
        let model = TimetableModel(fetchTerms: { list(a) },
                                   fetchTimetable: { Timetable(term: $0, meetings: []) },
                                   fetchCalendar: { Issue.record("Unexpected calendar request"); throw CancellationError() },
                                   recheckFullTerm: { term in
            confirmed = true
            try await cache.clear()
            return schedule(term)
        }, cache: cache)
        await model.load()
        #expect(confirmed && !model.isLoading)
        #expect(await store.schedule(a.id) == nil)
    }

    @Test func cachedTermsStillRefresh() async {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CampusCache(studentID: UUID().uuidString, root: root)
        await cache.write(list(a), key: "timetable.terms", query: true)
        var calls = 0
        let model = TimetableModel(fetchTerms: { calls += 1; return list(b) },
                                   fetchTimetable: { schedule($0) },
                                   fetchCalendar: { throw CancellationError() }, cache: cache)
        await model.load()
        #expect(calls == 1)
        #expect(model.visibleTimetable?.term.id == b.id)
    }

    #if DEBUG
    @Test func timetableDiagnosticsRedactNetworkErrorsAndIgnoreCancellation() async {
        let marker = UUID().uuidString
        let model = TimetableModel(fetchTerms: {
            try await TimetableModel.diagnosedRead("terms") {
                throw URLError(.timedOut, userInfo: [NSLocalizedDescriptionKey: marker])
            }
        }, fetchTimetable: { schedule($0) }, fetchCalendar: { throw CancellationError() })
        await model.load()
        #expect(model.problem == .network && !model.isLoading)
        #expect(AppDebug.entries.contains { $0.contains("timetable.terms id=") && $0.contains("retries=") })
        #expect(!AppDebug.entries.contains { $0.contains(marker) })
        let cancelled = TimetableModel(fetchTerms: {
            try await TimetableModel.diagnosedRead("terms") { throw URLError(.cancelled) }
        }, fetchTimetable: { schedule($0) }, fetchCalendar: { throw CancellationError() })
        await cancelled.load()
        #expect(cancelled.problem == nil && !cancelled.isLoading && cancelled.loadInterrupted)
    }

    @Test func timeDiagnosticsAreExported() async throws {
        let start = AppDebug.entries.last
        let model = TimetableModel(fetchTerms: { list(a) }, fetchTimetable: { term in
            let headers = ["一", "二", "三", "四", "五", "六", "日"].map { "<th>星期\($0)</th>" }.joined()
            let empty = String(repeating: "<td><div class='kbcontent'></div></td>", count: 6)
            let html = """
            <table id='kbtable'><tbody><tr><th></th>\(headers)</tr>
            <tr><th>第一大节</th><td><div class='kbcontent'>privateCourse<br>
            <font title='周次(节次)'>1-16(周)[privateSection节]</font></div></td>\(empty)</tr>
            <tr><th>备注</th><td colspan='7'></td></tr></tbody></table>
            """
            return try TimetableParser().parse(from: html, term: term, maxWeek: 30, maxSection: 12)
        }, fetchCalendar: { throw CancellationError() })
        await model.load()
        #expect(model.problem == .unreadable)
        let entries = AppDebug.entries
        let recent = entries.dropFirst(start.flatMap { entries.lastIndex(of: $0) }.map { $0 + 1 } ?? 0)
        let event = try #require(recent.first { $0.contains("timetable.schedule.time field=sections reason=invalidNumber") })
        let request = try #require(event.split(separator: " ").dropFirst().first)
        #expect(recent.contains { $0.contains("\(request) timetable.schedule failed reason=\(WUSTErrorCode.format.rawValue)") })
        #expect(!recent.contains { $0.contains("privateCourse") || $0.contains("privateSection") })
    }
    #endif

    @Test func currentSemesterFailureDoesNotReuseLastYearsCourses() async throws {
        let old = AcademicTerm(id: "2025-2026-1", name: "去年")
        let current = AcademicTerm(id: "2026-2027-1", name: "本学期")
        var failure: Error? = TimetableError.invalidTimeFormat
        let model = TimetableModel(fetchTerms: {
            AcademicTermList(terms: [current, old], selectedTermID: current.id)
        }, fetchTimetable: { term in
            if term == current, let failure { throw failure }
            return schedule(term)
        }, fetchCalendar: { throw TimetableError.teachingWeekNotFound })
        await model.load()
        #expect(model.problem == .unreadable)
        model.choose(old)
        for _ in 0..<200 {
            if model.visibleTimetable?.term == old && !model.isLoading { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.visibleTimetable?.term == old)
        failure = TimetableError.selectionNotReflected
        model.choose(current)
        for _ in 0..<200 {
            if model.problem != nil && !model.isLoading { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.problem == .queryMismatch)
        #expect(model.visibleTimetable == nil)
        failure = URLError(.notConnectedToInternet)
        await model.load(refresh: true)
        #expect(model.problem == .network)
        failure = nil
        await model.load(refresh: true)
        #expect(model.visibleTimetable?.term == current)
    }

    @Test func malformedFutureTermDoesNotInvalidateCurrentSchedule() async throws {
        let current = AcademicTerm(id: "2026-2027-1", name: "秋")
        let next = AcademicTerm(id: "2026-2027-2", name: "春")
        let calendar = try TeachingCalendar(referenceDate: AcademicDate(yyyyMMdd: "20260907"), referenceWeek: 1, totalWeeks: 20)
        let date = try #require(TimetableCampus.calendar.date(from: DateComponents(year: 2026, month: 12, day: 28)))
        var probed = false
        let model = TimetableModel(fetchTerms: {
            AcademicTermList(terms: [next, current], selectedTermID: current.id)
        }, fetchTimetable: { term in
            if term == next {
                probed = true
                throw TimetableError.tableNotFound
            }
            return schedule(term)
        }, fetchCalendar: { calendar }, clock: { _ in date })
        await model.load()
        #expect(probed)
        #expect(model.problem == nil)
        #expect(model.visibleTimetable?.term == current)
    }

    @Test func legacyCoursesAndWatchConversion() throws {
        let meetings = schedule(b).meetings
        let migrated = CustomCourseStore.decode(try JSONEncoder().encode([b.id: meetings]))
        #expect(migrated.entries[b.id]?.values.compactMap(\.meeting) == meetings)
        let restored = CustomCourseStore.decode(try JSONEncoder().encode(migrated))
        #expect(restored.entries == migrated.entries)
        let versioned = CustomCourseStore.decode(try JSONEncoder().encode(migrated.legacy))
        #expect(versioned.entries[b.id]?.values.compactMap(\.meeting) == meetings)
        #expect(CustomCourseStore.decode(nil).entries.isEmpty)
        let calendar = try TeachingCalendar(referenceDate: AcademicDate(date: .now), referenceWeek: 1, totalWeeks: 20)
        let snapshot = WatchScheduleBuilder.make(meetings: meetings, calendar: calendar, campus: .huangjiahu)
        #expect(snapshot?.courses.first?.name == b.name)
        #expect(snapshot?.totalWeeks == 20)
    }

    @Test(arguments: [true, false])
    func advancesOnlyAfterLastClassDay(hasNextClasses: Bool) async throws {
        let old = AcademicTerm(id: "2026-2027-2", name: "春")
        let next = AcademicTerm(id: "2027-2028-1", name: "秋")
        let later = AcademicTerm(id: "2027-2028-2", name: "下一年春")
        let calendar = try TeachingCalendar(referenceDate: AcademicDate(yyyyMMdd: "20270301"), referenceWeek: 1, totalWeeks: 22)
        var now = try #require(TimetableCampus.calendar.date(from: DateComponents(year: 2027, month: 3, day: 10, hour: 23, minute: 59)))
        var calls = [String]()
        var portal = old.id
        let model = TimetableModel(fetchTerms: {
            AcademicTermList(terms: [later, old, next], selectedTermID: portal)
        }, fetchTimetable: { term in
            calls.append(term.id)
            if term == old {
                return Timetable(term: old, meetings: [
                    CourseMeeting(name: "最后一节", weekday: .wednesday, weeks: [2, 1], sections: [1]),
                    CourseMeeting(name: "较早", weekday: .sunday, weeks: [1], sections: [3])
                ])
            }
            return Timetable(term: term, meetings: hasNextClasses ? [
                CourseMeeting(name: "秋季课程", weekday: .monday, weeks: [3], sections: [3])
            ] : [])
        }, fetchCalendar: { calendar }, clock: { _ in now })
        await model.load()
        #expect(calls == [old.id])
        portal = next.id
        await model.load(refresh: true)
        #expect(model.selectedTerm == old)
        #expect(!calls.contains(next.id))
        now.addTimeInterval(60)
        await model.load()
        #expect(calls.last == next.id)
        #expect(!calls.contains(later.id))
        #expect(model.selectedTerm == (hasNextClasses ? next : old))
        #expect(model.calendar == (hasNextClasses ? nil : calendar))
        if hasNextClasses { #expect(model.week == 3) }
    }

    @Test func earlyPublishedSemesterSurvivesReload() async throws {
        let old = AcademicTerm(id: "2026-2027-1", name: "秋")
        let next = AcademicTerm(id: "2026-2027-2", name: "春")
        let calendar = try TeachingCalendar(referenceDate: AcademicDate(yyyyMMdd: "20260907"), referenceWeek: 1, totalWeeks: 20)
        let date = try #require(TimetableCampus.calendar.date(from: DateComponents(year: 2026, month: 12, day: 28)))
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CampusCache(studentID: UUID().uuidString, root: root)
        func make() -> TimetableModel {
            TimetableModel(fetchTerms: { AcademicTermList(terms: [next, old], selectedTermID: old.id) },
                           fetchTimetable: { schedule($0) }, fetchCalendar: { calendar }, cache: cache, clock: { _ in date })
        }
        let model = make()
        await model.load()
        #expect(model.selectedTerm == next)
        #expect(model.calendar == nil)
        let restored = make()
        await restored.load()
        #expect(restored.selectedTerm == next)
        #expect(restored.calendar == nil)
    }

    @Test func visibleTermUpdatesAfterCourseEdits() async throws {
        let model = TimetableModel(fetchTerms: { list(a) }, fetchTimetable: { schedule($0) },
                                   fetchCalendar: { throw CancellationError() })
        await model.load()
        let order = model.courseOrder
        let weeks = model.weekCount
        let extra = CourseMeeting(name: "extra", weekday: .monday, weeks: [weeks + 2], sections: [1])
        try model.addCustomCourse(extra, termID: a.id)
        #expect(model.weekCount == weeks + 2 && model.courseOrder["extra"] != nil)
        model.week = weeks + 2
        #expect(model.weeklyMeetings == [extra])
        try model.removeCustomCourse(extra)
        #expect(model.weekCount == weeks && model.courseOrder == order)
        // Removing the last extra week clamps the selection to the last imported week.
        #expect(model.week == weeks)
        #expect(model.weeklyMeetings == schedule(a).meetings(inWeek: weeks))
    }

    @Test func customCourseExtendsLastDay() async throws {
        let old = AcademicTerm(id: "2026-2027-1", name: "秋")
        let next = AcademicTerm(id: "2026-2027-2", name: "春")
        let calendar = try TeachingCalendar(referenceDate: AcademicDate(yyyyMMdd: "20260907"), referenceWeek: 1, totalWeeks: 20)
        var now = try #require(TimetableCampus.calendar.date(from: DateComponents(year: 2026, month: 9, day: 27)))
        let model = TimetableModel(fetchTerms: { AcademicTermList(terms: [old, next], selectedTermID: old.id) },
                                   fetchTimetable: { schedule($0) }, fetchCalendar: { calendar }, clock: { _ in now })
        try model.addCustomCourse(CourseMeeting(name: "自建课", weekday: .sunday, weeks: [3], sections: [2]), termID: old.id)
        await model.load()
        #expect(model.selectedTerm == old)
        now.addTimeInterval(86400)
        await model.load()
        #expect(model.selectedTerm == next)
    }

    @Test func missingCalendarKeepsCurrentTerm() async {
        let old = AcademicTerm(id: "2026-2027-1", name: "秋")
        let next = AcademicTerm(id: "2026-2027-2", name: "春")
        let model = TimetableModel(fetchTerms: { AcademicTermList(terms: [next, old], selectedTermID: old.id) },
                                   fetchTimetable: { schedule($0) }, fetchCalendar: { throw CocoaError(.fileReadUnknown) })
        await model.load()
        #expect(model.selectedTerm == old)
        #expect(model.visibleTimetable == schedule(old))
    }
}
