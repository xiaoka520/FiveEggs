import CryptoKit
import Foundation
import WUSTFoundation

nonisolated struct AcademicEvent: Hashable, Sendable {
    enum Kind: String, Sendable { case course, exam }
    let kind: Kind
    let term: String
    let title: String
    let start: Date
    let end: Date
    let location: String?
    let notes: String?

    var scope: String { kind.rawValue + "-" + Self.digest(term) }

    var id: String {
        // 保留已同步考试和已导出 ICS 的旧标识，避免改标题后生成重复事件。
        var identityTitle = title
        if kind == .exam, let space = title.firstIndex(of: " "), ["考试", "Exam"].contains(String(title[..<space])) {
            identityTitle.insert(contentsOf: " ·", at: space)
        }
        return Self.digest([kind.rawValue, identityTitle, String(start.timeIntervalSince1970)].joined(separator: "\n"))
    }

    static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

struct AcademicEvents {
    var events: [AcademicEvent] = []
    private var incomplete = Set<AcademicEvent.Kind>()
    private(set) var skipped = 0
    private var customScope: String?
    private static let customTerm = "custom-exams"

    // Only reconcile removals for a complete, nonempty category in the same term.
    var completeScopes: Set<String> {
        var scopes = Set(events.filter { !incomplete.contains($0.kind) }.map(\.scope))
        if let customScope { scopes.insert(customScope) }
        return scopes
    }
    // A missing cache must never be treated as an empty timetable.
    var courseTerm: String?
    var examTerm: String?

    mutating func addCourses(term: String, schedule: WatchSnapshot.Schedule, meetings: [CourseMeeting]) {
        courseTerm = term
        let calendar = WatchSnapshot.calendar
        for (course, meeting) in zip(schedule.courses, meetings) {
            if course.weeks.isEmpty { skipped += 1; incomplete.insert(.course) }
            for week in Set(course.weeks) {
                guard week > 0, week <= schedule.totalWeeks, (1...7).contains(course.weekday),
                      let first = course.startMinute, let last = course.endMinute, first < last,
                      let day = calendar.date(byAdding: .day, value: (week - 1) * 7 + course.weekday - 1,
                                              to: schedule.firstMonday) else { skipped += 1; incomplete.insert(.course); continue }
                let notes = [String(localized: "第 \(week) 周"), course.sections, meeting.teacher]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
                events.append(.init(kind: .course, term: term, title: course.name,
                                    start: day.addingTimeInterval(Double(first * 60)),
                                    end: day.addingTimeInterval(Double(last * 60)),
                                    location: course.location, notes: notes))
            }
        }
    }

    mutating func addExams(_ schedule: ExamSchedule) {
        examTerm = schedule.query.termID
        appendExams(schedule.arrangements, term: schedule.query.termID)
    }

    // A successful local read is authoritative even when the last custom exam was deleted.
    mutating func addCustomExams(_ entries: [CustomExam]) {
        customScope = "exam-" + AcademicEvent.digest(Self.customTerm)
        if !entries.isEmpty { examTerm = String(localized: "含自定义考试") }
        appendExams(entries.map(\.arrangement), term: Self.customTerm)
    }

    private mutating func appendExams(_ exams: [ExamArrangement], term: String) {
        for exam in exams {
            guard let time = exam.timeRange, time.start < time.end, !exam.courseName.isEmpty
            else { skipped += 1; incomplete.insert(.exam); continue }
            let room = [academicText(exam.campus), academicText(exam.location)].compactMap { $0 }.joined(separator: " ")
            events.append(.init(kind: .exam, term: term, title: String(localized: "考试 \(exam.courseName)"),
                                start: time.start, end: time.end, location: room.isEmpty ? nil : room,
                                notes: academicText(exam.examSession)))
        }
    }

    var ordered: [AcademicEvent] {
        var ids = Set<String>()
        return events.filter { ids.insert($0.id).inserted }.sorted { ($0.start, $0.title) < ($1.start, $1.title) }
    }
}

nonisolated enum ICalendar {
    static func data(_ events: [AcademicEvent], now: Date = .now) -> Data {
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.calendar = Calendar(identifier: .gregorian)
        clock.timeZone = TimeZone(secondsFromGMT: 0)
        clock.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let stamp = clock.string(from: now)
        var lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//FiveEggs//Academic Calendar//EN", "CALSCALE:GREGORIAN"]
        for event in events {
            lines += ["BEGIN:VEVENT", "UID:\(event.id)@fiveeggs.listfx.top", "DTSTAMP:\(stamp)",
                      "DTSTART:\(clock.string(from: event.start))", "DTEND:\(clock.string(from: event.end))",
                      "SUMMARY:\(escape(event.title))"]
            if let location = event.location { lines.append("LOCATION:" + escape(location)) }
            if let notes = event.notes { lines.append("DESCRIPTION:" + escape(notes)) }
            lines.append("END:VEVENT")
        }
        lines.append("END:VCALENDAR")
        return Data(lines.map(fold).joined(separator: "\r\n").appending("\r\n").utf8)
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,")
    }

    // RFC 5545 folds at 75 octets, including the continuation space.
    private static func fold(_ line: String) -> String {
        var result = ""
        var bytes = 0
        for scalar in line.unicodeScalars {
            let count = scalar.utf8.count
            if bytes + count > 75 { result += "\r\n "; bytes = 1 }
            result.unicodeScalars.append(scalar)
            bytes += count
        }
        return result
    }
}
