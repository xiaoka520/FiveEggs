import Foundation
import WUSTFoundation
#if os(iOS)
import BackgroundTasks
#endif

nonisolated struct MeterSample: Codable, Equatable, Sendable {
    let date: Date
    let quantity: Double?
    let balance: Double?
    // Older records may contain estimates. Only export explicitly measured balances.
    var measuredBalance: Bool?

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }

    static func start(daysAgo: Int, now: Date = .now) -> Date {
        calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: now))!
    }
}

struct MeterHistory: Codable {
    typealias Bookmark = CampusElectricityLocation.Bookmark
    let account: String
    let meter: Bookmark
    var samples: [MeterSample]
    var reminderID: String?

    var reminder: MeterReminder? {
        reminderID.map { MeterReminder(id: $0, address: meter.address) }
    }

    static func reconcile(_ studentID: String, keeping saved: CampusMeterPreferences? = nil) {
        guard let histories = try? read(studentID) else { return }
        for history in histories {
            if let saved, saved.account == history.account,
               saved.primary == history.meter || saved.additional == history.meter { continue }
            history.reminder?.disable()
        }
    }

    static func item(for studentID: String) -> LearningItem {
        LearningItem(service: "campusCard.history", studentID: studentID, cloud: false)
    }

    static func read(_ studentID: String) throws -> [Self] {
        guard let data = try item(for: studentID).read() else { return [] }
        return try PropertyListDecoder().decode([Self].self, from: data)
    }

    static func record(_ reading: CampusElectricityReading, meter: Bookmark,
                       saved: CampusMeterPreferences, studentID: String) throws -> Self? {
        let meters = [saved.primary, saved.additional].compactMap { $0 }
        guard meters.contains(meter) else { return nil }
        var histories = try read(studentID).filter { $0.account == saved.account && meters.contains($0.meter) }
        let previous = histories.first { $0.meter == meter }
        var samples = previous?.samples.filter {
            $0.date >= MeterSample.start(daysAgo: 29) && $0.date < MeterSample.start(daysAgo: 0)
        } ?? []
        samples.append(MeterSample(date: .now, quantity: reading.quantity.map { NSDecimalNumber(decimal: $0).doubleValue },
                                   balance: (reading.balance ?? reading.estimatedBalance).map { NSDecimalNumber(decimal: $0).doubleValue },
                                   measuredBalance: reading.balance != nil))
        histories.removeAll { $0.meter == meter }
        let history = Self(account: saved.account, meter: meter, samples: samples,
                           reminderID: previous?.reminderID ?? "meter." + UUID().uuidString)
        histories.append(history)
        try item(for: studentID).write(PropertyListEncoder().encode(histories))
        history.reminder?.update(samples)
        return history
    }

    nonisolated static let refreshID = "top.listfx.FiveEggs.meters.refresh"

    static func schedule() {
        #if os(iOS)
        let request = BGAppRefreshTaskRequest(identifier: refreshID)
        request.earliestBeginDate = MeterSample.start(daysAgo: -1).addingTimeInterval(6 * 3600)
        try? BGTaskScheduler.shared.submit(request)
        #endif
    }
}
