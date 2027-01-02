import Foundation

enum CampusShortcutData {
    static let calendar = WatchSnapshot.calendar

    struct Entry {
        let name: String
        let start: Date?
        let location: String?
        let sections: String?

        var datedDescription: String {
            [start.map(CampusShortcutData.dayLabel), description].compactMap { $0 }.joined(separator: "\n")
        }

        var description: String {
            let time = start.map { date in
                var format = Date.FormatStyle(date: .omitted, time: .shortened)
                format.timeZone = calendar.timeZone
                return date.formatted(format)
            } ?? sections
            return [time, name, location].compactMap { $0 }.joined(separator: "，")
        }
    }

    static func dayLabel(_ day: Date) -> String {
        var format = Date.FormatStyle()
        format.timeZone = calendar.timeZone
        return day.formatted(format.month().day().weekday())
    }

    static func entries(_ schedule: WatchSnapshot.Schedule, on date: Date) throws -> [Entry] {
        let day = calendar.startOfDay(for: date)
        guard let end = calendar.date(byAdding: .weekOfYear, value: schedule.totalWeeks, to: schedule.firstMonday),
              day >= schedule.firstMonday, day < end else { throw Failure.outsideTerm }
        return schedule.courses(on: day).map { course in
            Entry(name: course.name,
                  start: course.startMinute.flatMap { calendar.date(byAdding: .minute, value: $0, to: day) },
                  location: course.location, sections: course.sections)
        }
    }

    static func next(_ schedule: WatchSnapshot.Schedule, after now: Date) throws -> Entry {
        var day = max(calendar.startOfDay(for: now), schedule.firstMonday)
        guard let end = calendar.date(byAdding: .weekOfYear, value: schedule.totalWeeks, to: schedule.firstMonday),
              day < end else { throw Failure.outsideTerm }
        while day < end {
            let courses = try entries(schedule, on: day)
            guard courses.allSatisfy({ $0.start != nil }) else { throw Failure.unknownTime }
            if let next = courses.first(where: { ($0.start ?? .distantPast) > now }) { return next }
            guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = tomorrow
        }
        throw Failure.noCourse
    }

    static func nextExam(_ exams: [WatchSnapshot.Exam], after now: Date) throws -> Entry {
        let upcoming = exams.compactMap { exam -> (Date, WatchSnapshot.Exam)? in
            guard let start = exam.start, start > now else { return nil }
            return (start, exam)
        }
        guard let (date, exam) = upcoming.min(by: { $0.0 < $1.0 }) else {
            throw exams.contains { $0.start == nil } ? Failure.unknownTime : Failure.noExam
        }
        return Entry(name: exam.name, start: date, location: exam.location ?? exam.campus, sections: nil)
    }

    @MainActor static func content() async throws -> WatchSnapshot.Content {
        let runtime = FiveEggsRuntime.shared
        runtime.loadSavedAccount()
        guard let source = runtime.session?.companionData else { throw Failure.signIn }
        await source.refreshCompanionCache()
        try Task.checkCancellation()
        guard runtime.session?.companionData === source else { throw Failure.signIn }
        return source.content
    }

    static func schedule() async throws -> WatchSnapshot.Schedule {
        guard let schedule = try await content().schedule else { throw Failure.schedule }
        return schedule
    }

    enum Failure: LocalizedError {
        case signIn, schedule, outsideTerm, unknownTime, noCourse, exams, noExam, shop, inventory, shuttle

        var errorDescription: String? {
            switch self {
            case .signIn: String(localized: "请先在五颗蛋登录校园账号。")
            case .schedule: String(localized: "请先在五颗蛋刷新课表。")
            case .outsideTerm: String(localized: "日期不在已保存的学期内，请刷新课表。")
            case .unknownTime: String(localized: "有安排尚未确定时间，请打开五颗蛋查看。")
            case .noCourse: String(localized: "本学期已保存的课表里没有后续课程。")
            case .exams: String(localized: "请先在五颗蛋刷新考试安排。")
            case .noExam: String(localized: "已保存的考试安排里没有后续考试。")
            case .shop: String(localized: "请先在五颗蛋选择洗衣房。")
            case .shuttle: String(localized: "校车时刻表暂不可用。")
            case .inventory: String(localized: "暂时查不到空闲洗衣机，请稍后重试。")
            }
        }
    }
}
