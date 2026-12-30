import CryptoKit
import Foundation
import WUSTFoundation

/// One private record per school account, card and saved meter. Local notification
/// identifiers, delivery times, estimates and the meter address never enter the payload.
nonisolated struct CloudMeterHistory: Codable, Equatable, Sendable {
    var samples: [MeterSample]
    var reminder: CloudTimetable.Version<Bool>?

    static func daily(_ samples: [MeterSample], now: Date) -> [MeterSample] {
        let calendar = MeterSample.calendar
        let first = MeterSample.start(daysAgo: 29, now: now)
        let end = MeterSample.start(daysAgo: -1, now: now)
        var days: [Date: MeterSample] = [:]
        for sample in samples where sample.date >= first && sample.date < end {
            let day = calendar.startOfDay(for: sample.date)
            if let previous = days[day], previous.date >= sample.date { continue }
            days[day] = sample
        }
        return days.values.sorted { $0.date < $1.date }
    }

    func merging(_ remote: Self?, now: Date) -> Self? {
        let readings = ((remote?.samples ?? []) + samples).compactMap { reading -> MeterSample? in
            let balance = reading.measuredBalance == true ? reading.balance : nil
            guard reading.quantity != nil || balance != nil else { return nil }
            return MeterSample(date: reading.date, quantity: reading.quantity, balance: balance,
                               measuredBalance: balance != nil)
        }
        let result = Self(samples: Self.daily(readings, now: now), reminder: .latest(reminder, remote?.reminder))
        // Rewrite expired remote samples, but do not create a record just to store an empty list.
        return remote == nil && result.samples.isEmpty && result.reminder == nil ? nil : result
    }
}

extension CloudSyncTasks {
    func syncMeterHistory(_ session: CampusCardSession, studentID: String, recordName: String) async throws {
        try checkActive()
        let card = CampusCardSync(studentID: studentID)
        guard !studentID.isEmpty, session.studentID == studentID, !session.closed, !card.explicitlySignedOut else { return }
        let item = CampusMeterPreferences.item(for: studentID)
        guard let data = try item.read() else { return }
        let saved = try JSONDecoder().decode(CampusMeterPreferences.self, from: data)
        guard !session.signedIn || session.account == saved.account else { return }

        func validate() throws {
            try checkActive()
            guard !session.closed, !card.explicitlySignedOut, try item.read() == data,
                  !session.signedIn || session.account == saved.account else { throw CancellationError() }
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let account = CloudPayloadCrypto.recordName(studentID: saved.account)
        for meter in [saved.primary, saved.additional].compactMap({ $0 }) {
            try validate()
            let key = SHA256.hash(data: try encoder.encode(meter)).map { String(format: "%02x", $0) }.joined()
            let name = recordName + "-usage-v1-" + account + "-" + key
            func matches(_ history: MeterHistory) -> Bool {
                history.account == saved.account && history.meter == meter
            }
            let merged = try await store.exchange(CloudMeterHistory.self, id: name) { remote in
                try validate()
                let local = try MeterHistory.read(studentID).first(where: matches)
                return CloudMeterHistory(samples: local?.samples ?? [], reminder: local?.reminder?.preference)
                    .merging(remote, now: .now)
            }
            try validate()
            guard let merged else { continue }
            // A local query or notification preference may have changed during the exchange.
            var histories = try MeterHistory.read(studentID)
            let old = histories.first(where: matches)
            let samples = CloudMeterHistory.daily((old?.samples ?? []) + merged.samples, now: .now)
            guard old != nil || !samples.isEmpty || merged.reminder != nil else { continue }
            let history = MeterHistory(account: saved.account, meter: meter, samples: samples,
                                       reminderID: old?.reminderID ?? "meter." + UUID().uuidString)
            guard let reminder = history.reminder else { continue }
            let preference = MeterReminder.Preference.latest(reminder.preference, merged.reminder)
            let changed = old?.samples != samples || old?.reminderID == nil
            guard changed || preference != reminder.preference else { continue }
            if changed {
                histories.removeAll(where: matches)
                histories.append(history)
                try MeterHistory.item(for: studentID).write(PropertyListEncoder().encode(histories))
            }
            if let preference, preference != reminder.preference { reminder.apply(preference) }
            session.receivedHistory(history)
            if reminder.enabled { reminder.update(samples) }
        }
    }
}
