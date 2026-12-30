import Foundation
import UserNotifications

struct MeterReminder {
    let id: String
    let address: String

    var enabled: Bool { UserDefaults.standard.bool(forKey: id) }

    private var modifiedKey: String { id + ".modifiedAt" }
    typealias Preference = CloudTimetable.Version<Bool>

    var preference: Preference? {
        if let date = UserDefaults.standard.object(forKey: modifiedKey) as? Date {
            return Preference(value: enabled, modifiedAt: date)
        }
        return enabled ? Preference(value: true, modifiedAt: .distantPast) : nil
    }

    func apply(_ value: Preference) {
        UserDefaults.standard.set(value.value, forKey: id)
        UserDefaults.standard.set(value.modifiedAt, forKey: modifiedKey)
        if !value.value { cancel() }
    }

    private var fireDateKey: String { id + ".fireDate" }

    func cancel() {
        UserDefaults.standard.removeObject(forKey: fireDateKey)
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
    }

    func disable() {
        UserDefaults.standard.removeObject(forKey: modifiedKey)
        UserDefaults.standard.removeObject(forKey: id)
        cancel()
    }

    func update(_ samples: [MeterSample]) {
        guard enabled else { return }
        let now = Date.now
        let kind = MeterKind(address)
        guard let date = MeterForecast(samples, kind: kind, now: now)?.reminderDate(now: now) else {
            cancel()
            return
        }
        // A new reading inside the same low-power window must not repeat a delivered alert.
        if let previous = UserDefaults.standard.object(forKey: fireDateKey) as? Date,
           previous <= Date.now || abs(previous.timeIntervalSince(date)) < 1 { return }
        var components = MeterSample.calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        components.calendar = MeterSample.calendar
        components.timeZone = MeterSample.calendar.timeZone
        let content = UNMutableNotificationContent()
        let name = kind == .airConditioner ? "空调" : (kind == .lighting ? "照明" : "宿舍")
        content.title = "\(name)电量提醒"
        content.body = "按近期用电量估算，剩余电量可能在 24 小时内用完。建议查看最新余额，按需充值。"
        content.sound = .default
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        let key = fireDateKey
        UserDefaults.standard.set(date, forKey: key)
        UNUserNotificationCenter.current().add(.init(identifier: id, content: content, trigger: trigger)) { error in
            if error != nil {
                if UserDefaults.standard.object(forKey: key) as? Date == date {
                    UserDefaults.standard.removeObject(forKey: key)
                }
                AppDebug.log("meter.reminder.schedule.failed")
            }
        }
    }
}

final class MeterNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = MeterNotificationDelegate()

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
