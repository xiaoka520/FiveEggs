import Foundation
import UserNotifications

extension MeterSample {
    static func reminderDate(_ samples: [Self], now: Date = .now) -> Date? {
        guard let last = samples.last, let left = last.quantity, left > 0,
              let rate = dailyUse(samples, now: now) else { return nil }
        let remaining = left / rate * 86400 - now.timeIntervalSince(last.date)
        guard remaining > 0, remaining <= 48 * 3600 else { return nil }
        return now.addingTimeInterval(max(2, remaining - 24 * 3600))
    }
}

struct MeterReminder {
    let id: String
    let address: String

    var enabled: Bool { UserDefaults.standard.bool(forKey: id) }

    private var fireDateKey: String { id + ".fireDate" }

    func cancel() {
        UserDefaults.standard.removeObject(forKey: fireDateKey)
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
    }

    func disable() {
        UserDefaults.standard.removeObject(forKey: id)
        cancel()
    }

    func update(_ samples: [MeterSample]) {
        guard enabled else { return }
        guard let date = MeterSample.reminderDate(samples) else {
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
        let name = address.contains("空调") && !address.contains("非空调") ? "空调" : (address.contains("照明") ? "照明" : "宿舍")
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
