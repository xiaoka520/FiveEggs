import Foundation

enum TimetableCampus: String, CaseIterable, Identifiable {
    case huangjiahu
    case qingshan

    nonisolated static let storageKey = "timetableCampus"

    var id: Self { self }

    var title: String {
        switch self {
        case .huangjiahu: "黄家湖"
        case .qingshan: "青山"
        }
    }

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()

    /// [1, 2, 3, 5] → [1...3, 5...5]
    static func runs(_ values: [Int]) -> [ClosedRange<Int>] {
        var result: [ClosedRange<Int>] = []
        for value in Set(values).sorted() {
            if let last = result.last, last.upperBound < Int.max, last.upperBound + 1 == value {
                result[result.count - 1] = last.lowerBound...value
            } else {
                result.append(value...value)
            }
        }
        return result
    }

    func classTime(sections: ClosedRange<Int>, location: String?) -> Range<Int>? {
        let campus = Self.allCases.first { location?.contains($0.title) == true } ?? self
        let periods = campus.periods
        let first = sections.lowerBound - 1
        let last = sections.upperBound - 1
        guard periods.indices.contains(first), periods.indices.contains(last) else { return nil }
        return periods[first].start..<periods[last].end
    }

    nonisolated static func timeLabel(_ range: Range<Int>) -> String {
        func format(_ minute: Int) -> String {
            String(format: "%02d:%02d", minute / 60, minute % 60)
        }
        return "\(format(range.lowerBound))–\(format(range.upperBound))"
    }

    // WUST's classroom schedule in effect since fall 2024.
    // https://jwc.wust.edu.cn/info/1371/42892.htm
    private var periods: [(start: Int, end: Int)] {
        let morning = switch self {
        case .huangjiahu: [(8, 20, 9, 5), (9, 15, 10, 0), (10, 20, 11, 5), (11, 15, 12, 0)]
        case .qingshan: [(8, 0, 8, 45), (8, 55, 9, 40), (10, 10, 10, 55), (11, 5, 11, 50)]
        }
        let afternoonAndEvening = [
            (14, 0, 14, 45), (14, 55, 15, 40), (16, 0, 16, 45),
            (16, 55, 17, 40), (18, 40, 19, 25), (19, 35, 20, 20),
            (20, 30, 21, 15), (21, 25, 22, 10)
        ]
        return (morning + afternoonAndEvening).map { ($0.0 * 60 + $0.1, $0.2 * 60 + $0.3) }
    }
}
