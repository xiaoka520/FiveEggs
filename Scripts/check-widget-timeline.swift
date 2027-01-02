// Compile with the shared snapshot models and the actual extension provider.
// See docs/optimization-plan.md for the command. No App Group or network access.
import Foundation
import WidgetKit

@main
struct WidgetTimelineCheck {
    static func main() {
        let calendar = WatchSnapshot.calendar
        let monday = calendar.date(from: DateComponents(year: 2027, month: 1, day: 4))!
        let courses = (1...7).map { day in
            WatchSnapshot.Course(name: "day-\(day)", location: "R", weekday: day, weeks: [1, 2],
                                 sections: "1", startMinute: 480, time: nil, endMinute: 540)
        }
        let schedule = WatchSnapshot.Schedule(firstMonday: monday, totalWeeks: 2, courses: courses)
        let exam = WatchSnapshot.Exam(name: "Exam", time: nil, start: monday.addingTimeInterval(3600),
                                      end: monday.addingTimeInterval(7200), location: nil, campus: nil, seat: nil)
        let washer = WatchSnapshot.Washer(name: "W", location: nil, estimatedEnd: monday)
        let data = CampusWidgetData(schedule: schedule, exams: [exam], washers: [washer])
        var count = 0
        for kind in CampusWidgetKind.allCases {
            let provider = CampusWidgetProvider(kind: kind)
            // Before term, two Mondays, both Sundays and the first day after term.
            for offset in [-1, 0, 6, 7, 13, 14] {
                let start = calendar.date(byAdding: .day, value: offset, to: monday)!
                for payload in [nil, data] {
                    let line = provider.timeline(at: start, data: payload)
                    let dates = line.entries.map(\.date)
                    precondition(dates == Set(dates).sorted() && dates.first == start)
                    precondition(dates.contains(calendar.date(byAdding: .day, value: 1, to: start)!))
                    for entry in line.entries {
                        let direct = provider.entry(at: entry.date, data: payload)
                        precondition(entry.events == direct.events && entry.todayCourses == direct.todayCourses)
                        precondition(entry.hasData == (payload != nil))
                        if kind == .timetable && entry.date >= monday.addingTimeInterval(14 * 86400) {
                            precondition(entry.events.isEmpty && entry.todayCourses.isEmpty)
                        }
                        count += 1
                    }
                    guard payload != nil, offset == 0 else { continue }
                    switch kind {
                    case .timetable:
                        precondition(dates.contains(monday.addingTimeInterval(460 * 60)))
                        precondition(dates.contains(monday.addingTimeInterval(480 * 60)))
                        precondition(dates.contains(monday.addingTimeInterval(540 * 60)))
                    case .exams, .laundry:
                        let expiry = monday.addingTimeInterval(kind == .exams ? 7200 : 600)
                        precondition(line.entries.first?.events.count == 1)
                        precondition(line.entries.first { $0.date == expiry }?.events.isEmpty == true)
                    }
                }
            }
        }
        print("Verified \(count) timeline entries")
    }
}
