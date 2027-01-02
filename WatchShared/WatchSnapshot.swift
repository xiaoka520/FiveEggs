import Foundation

nonisolated struct WatchSnapshot: Codable, Equatable, Sendable {
    static let contextKey = "fiveEggs.watch.snapshot.v1"
    static let refreshKey = "fiveEggs.watch.refresh.v1"
    static let manualKey = "manual"

    enum CampusStatus: String, Codable, Sendable {
        case ready, signInRequired, unavailable
    }

    struct Schedule: Codable, Equatable, Sendable {
        let firstMonday: Date
        let totalWeeks: Int
        let courses: [Course]

        func courses(on date: Date) -> [Course] {
            let calendar = WatchSnapshot.calendar
            let day = calendar.dateComponents([.day], from: firstMonday, to: calendar.startOfDay(for: date)).day ?? -1
            guard day >= 0, day / 7 < totalWeeks else { return [] }
            return courses.filter { $0.weekday == day % 7 + 1 && $0.weeks.contains(day / 7 + 1) }
                .sorted { ($0.startMinute ?? .max, $0.sections, $0.name) < ($1.startMinute ?? .max, $1.sections, $1.name) }
        }
    }

    struct Course: Codable, Equatable, Sendable {
        let name: String
        let location: String?
        let weekday: Int
        let weeks: [Int]
        let sections: String
        let startMinute: Int?
        let time: String?
        var endMinute: Int? = nil
    }

    struct Exam: Codable, Equatable, Sendable {
        let name: String
        let time: String?
        let start: Date?
        let end: Date?
        let location: String?
        let campus: String?
        let seat: String?
    }

    struct Washer: Codable, Equatable, Sendable {
        let name: String
        let location: String?
        let estimatedEnd: Date?
        var orderCreatedAt: Date? = nil
    }

    /// 关注的洗衣机及其当前是否空闲。只包含在 iPhone 上关注过的设备。
    struct IdleMachines: Codable, Equatable, Sendable {
        let shopName: String
        let machines: [Machine]
        let idleCount: Int

        struct Machine: Codable, Equatable, Sendable {
            let name: String
            let isIdle: Bool
        }
    }

    struct Content: Codable, Equatable, Sendable {
        let campusStatus: CampusStatus
        let schedule: Schedule?
        let exams: [Exam]?
        let laundrySignedIn: Bool
        let washers: [Washer]?
        var idleMachines: IdleMachines? = nil
    }

    struct TicketColor: Codable, Equatable, Sendable {
        let red, green, blue: Float
    }

    var ticketColor: TicketColor? = nil
    // Phone state only. Never sufficient to authorize a Watch login by itself.
    struct AcademicAccess: Codable, Equatable, Sendable {
        let binding: Data
        let campus: String
        let termID: String?
        let customCourses: Int
        let customExams: Int
        var loginPausedUntil: Date? = nil

        static let validity: TimeInterval = 24 * 60 * 60
    }
    struct CardAccess: Codable, Equatable, Sendable {
        let binding: Data
        let modifiedAt: Date
        var meterBookmarks: Data? = nil
    }
    var cardAccess: CardAccess? = nil
    var academicAccess: AcademicAccess? = nil
    var academicRefreshAt: Date? = nil
    let sentAt: Date
    // A missing payload clears the paired watch after campus sign-out.
    let content: Content?

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()
}
