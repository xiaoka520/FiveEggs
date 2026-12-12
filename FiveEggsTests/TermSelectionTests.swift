import Foundation
import Testing
import WUSTFoundation
@testable import FiveEggs

@MainActor
struct TermSelectionTests {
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

    @Test func legacyCoursesAndWatchConversion() throws {
        let meetings = schedule(b).meetings
        let migrated = CustomCourseStore.decode(try JSONEncoder().encode([b.id: meetings]))
        #expect(migrated.entries[b.id]?.values.compactMap(\.meeting) == meetings)
        let calendar = try TeachingCalendar(referenceDate: AcademicDate(date: .now), referenceWeek: 1, totalWeeks: 20)
        let snapshot = WatchScheduleBuilder.make(meetings: meetings, calendar: calendar, campus: .huangjiahu)
        #expect(snapshot?.courses.first?.name == b.name)
        #expect(snapshot?.totalWeeks == 20)
    }
}
