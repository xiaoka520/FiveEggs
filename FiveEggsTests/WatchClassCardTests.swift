import Foundation
import Testing
@testable import FiveEggs

struct WatchClassCardTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func automaticallySuggestsOnlyWithinTwentyMinutesOfClass() {
        let course = CampusWidgetEvent(name: "英语", location: "教二楼 408", start: start, end: nil)
        let boundary = start.addingTimeInterval(-1200)
        #expect(CampusWidgetEvent.nextClass(in: [course], at: boundary.addingTimeInterval(-1)) == nil)
        #expect(CampusWidgetEvent.nextClass(in: [course], at: boundary) == course)
        #expect(CampusWidgetEvent.nextClass(in: [course], at: start.addingTimeInterval(-1)) == course)
        #expect(CampusWidgetEvent.nextClass(in: [course], at: start) == nil)
    }

    @Test func shortBreakShowsNextRoomEvenBeforeCurrentClassEnds() {
        let current = CampusWidgetEvent(name: "英语", location: "教一楼 305",
                                        start: start.addingTimeInterval(-6000), end: start.addingTimeInterval(-600))
        let next = CampusWidgetEvent(name: "高数", location: "教二楼 408", start: start, end: nil)
        let later = CampusWidgetEvent(name: "物理", location: "教三楼 101",
                                      start: start.addingTimeInterval(180), end: nil)
        let card = CampusWidgetEvent.nextClass(in: [current, next, later], at: start.addingTimeInterval(-900))
        #expect(card?.name == "高数")
        #expect(card?.location == "教二楼 408")
    }

    @Test func doesNotInventTimeOrClassroom() {
        let unknown = CampusWidgetEvent(name: "待定", location: "教三楼", start: nil, end: nil)
        let online = CampusWidgetEvent(name: "网课", location: nil, start: start, end: nil)
        let now = start.addingTimeInterval(-300)
        #expect(CampusWidgetEvent.nextClass(in: [], at: now) == nil)
        #expect(CampusWidgetEvent.nextClass(in: [unknown], at: now) == nil)
        #expect(CampusWidgetEvent.nextClass(in: [unknown, online], at: now) == online)
    }
}
