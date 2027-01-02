#if DEBUG
import Foundation

extension WatchSnapshot {
    static var preview: Self {
        let calendar = Self.calendar
        let now = Date.now
        let today = calendar.startOfDay(for: now)
        let weekday = (calendar.component(.weekday, from: today) + 5) % 7 + 1
        let monday = calendar.date(byAdding: .day, value: 1 - weekday, to: today) ?? today
        return Self(ticketColor: TicketColor(red: 0.40, green: 0.30, blue: 0.63), cardAccess: .init(binding: Data(), modifiedAt: now,
                    meterBookmarks: Data(#"[{"address":"示例宿舍照明","fields":{"id":"demo"}},{"address":"示例宿舍空调","fields":{"id":"demo2"}}]"#.utf8)), sentAt: now, content: Content(
            campusStatus: .ready,
            schedule: Schedule(firstMonday: monday, totalWeeks: 18, courses: [
                Course(name: String(localized: "数据结构"), location: String(localized: "教四楼 402"), weekday: weekday,
                       weeks: [1], sections: String(localized: "第 1、2 节"), startMinute: 500, time: "08:20–10:00"),
                Course(name: String(localized: "大学物理"), location: String(localized: "教三楼 301"), weekday: weekday,
                       weeks: [1], sections: String(localized: "第 5、6 节"), startMinute: 840, time: "14:00–15:40"),
            ]),
            exams: [
                Exam(name: String(localized: "离散数学"), time: nil, start: now.addingTimeInterval(18 * 60),
                     end: now.addingTimeInterval(138 * 60), location: String(localized: "教四楼 402"), campus: String(localized: "黄家湖"), seat: "18"),
            ],
            laundrySignedIn: true,
            washers: [
                Washer(name: String(localized: "3 号洗衣机"), location: String(localized: "学生公寓洗衣房"),
                       estimatedEnd: now.addingTimeInterval(18 * 60 + 42)),
            ],
            idleMachines: IdleMachines(shopName: String(localized: "武汉科技大学黄家湖洗衣机"), machines: [
                IdleMachines.Machine(name: String(localized: "南楼 9-1"), isIdle: true),
                IdleMachines.Machine(name: String(localized: "南楼 9-2"), isIdle: true),
                IdleMachines.Machine(name: String(localized: "南楼 12-4"), isIdle: false),
            ], idleCount: 2)
        ))
    }
}
#endif
