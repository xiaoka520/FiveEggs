import Foundation
import Testing
import WUSTFoundation
@testable import FiveEggs

@MainActor
struct ShuttleDisplayTests {
    @Test func groupsAndSortsTripsWithoutRepeatingThemAsNotes() throws {
        let timetable = ShuttleDisplay(try schedule(title: "2026年通勤车（4月28日执行）", rows: [
            trip("12:30", route: "白沙洲大道"),
            trip("6:47", route: "友谊大道"),
            trip("6:47", route: "友谊大道"),
            trip("6:47", route: "临江大道"),
            trip("8:30", origin: "洪山校区"),
        ], notes: [" 06：47 · 青山校区 → 黄家湖校区 ", "节假日停运", "节假日停运", "校车 · 临时调整"]))

        let qingshan = try #require(timetable.directions.first { $0.id.origin == "青山校区" })
        #expect(qingshan.departures.map(\.departureTime) == ["6:47", "6:47", "12:30"])
        #expect(timetable.directions.count == 2)
        #expect(timetable.notes == ["节假日停运", "校车 · 临时调整"])
        #expect(timetable.showsSemesterNotice)
    }

    @Test func updatedTableDoesNotRepeatTheSemesterSupplement() throws {
        let timetable = ShuttleDisplay(try schedule(title: "2026年通勤车（4月28日执行）", rows: [
            trip("20:35", origin: "黄家湖校区", route: "经洪山校区"),
        ], notes: []))
        #expect(!timetable.showsSemesterNotice)
        #expect(ShuttleDisplay.clock("6：47") == "06:47")
    }

    private func trip(_ time: String, origin: String = "青山校区", route: String = "示例线路") -> [String: String] {
        ["departureTime": time, "origin": origin, "destination": origin == "黄家湖校区" ? "青山校区" : "黄家湖校区",
         "operatingDays": "周一至周五", "route": route]
    }

    private func schedule(title: String, rows: [[String: String]], notes: [String]) throws -> CampusShuttleSchedule {
        let data = try JSONSerialization.data(withJSONObject: ["title": title, "departures": rows, "notes": notes])
        return try JSONDecoder().decode(CampusShuttleSchedule.self, from: data)
    }
}
