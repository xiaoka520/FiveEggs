import Foundation

nonisolated enum MeterKind {
    case lighting, airConditioner, unknown

    init(_ address: String?) {
        let text = address ?? ""
        switch (text.contains("空调"), text.contains("照明")) {
        case (true, false) where !text.contains("非空调"): self = .airConditioner
        case (false, true) where !text.contains("非照明"): self = .lighting
        default: self = .unknown
        }
    }

    // One decision covers the entire night, including the following morning.
    private func overnight(_ day: Date, calendar: Calendar) -> Bool {
        guard self == .lighting else { return true }
        let weekday = calendar.component(.weekday, from: day)
        if weekday == 6 || weekday == 7 { return true }
        // Approximate summer schedule by the date the night starts (MMDD).
        let date = calendar.component(.month, from: day) * 100 + calendar.component(.day, from: day)
        return (512...1014).contains(date)
    }

    func supply(on day: Date, calendar: Calendar) -> DateInterval {
        let morning = overnight(day.addingTimeInterval(-86400), calendar: calendar)
        let evening = overnight(day, calendar: calendar)
        return DateInterval(start: day.addingTimeInterval(morning ? 0 : 6 * 3600),
                            end: day.addingTimeInterval(evening ? 86400 : 23 * 3600 + 50 * 60))
    }
}

nonisolated struct MeterForecast {
    let dailyUse: Double
    let depletion: Date

    func reminderDate(now: Date) -> Date? {
        let remaining = depletion.timeIntervalSince(now)
        guard remaining > 0, remaining <= 48 * 3600 else { return nil }
        return now.addingTimeInterval(max(2, remaining - 86400))
    }

    init?(_ samples: [MeterSample], kind: MeterKind, now: Date = .now) {
        let calendar = MeterSample.calendar
        let cutoff = MeterSample.start(daysAgo: 29, now: now)
        let recent = samples.filter { $0.date >= cutoff && $0.date <= now }
        guard let last = recent.last, var left = last.quantity, left.isFinite, left >= 0,
              now.timeIntervalSince(last.date) <= 48 * 3600 else { return nil }
        let week = MeterSample.start(daysAgo: 7, now: now)
        let halfLife = kind == .airConditioner ? 3.0 : 7.0

        // Fit hourly consumption against the weekend share of each reading interval.
        // Splitting the exposure at midnight avoids assigning a whole gap to its end date.
        var observations: [(share: Double, rate: Double, weight: Double)] = []
        var recentDuration = 0.0
        var hasRecentUse = false
        var elapsed = 0.0, weightedDuration = 0.0
        var weight = 0.0, weightedUse = 0.0, weekendWeight = 0.0
        for (a, b) in zip(recent, recent.dropFirst()) {
            let duration = b.date.timeIntervalSince(a.date)
            guard let before = a.quantity, let after = b.quantity, before.isFinite,
                  before >= after, after >= 0, duration > 0, duration <= 48 * 3600 else { continue }
            var day = calendar.startOfDay(for: a.date)
            var hours = 0.0, weekend = 0.0
            while day < b.date {
                let supply = kind.supply(on: day, calendar: calendar)
                let active = max(0, min(supply.end, b.date).timeIntervalSince(max(supply.start, a.date))) / 3600
                hours += active
                if calendar.isDateInWeekend(day) { weekend += active }
                day.addTimeInterval(86400)
            }
            guard hours > 0 else { continue }
            let decay = exp2(-last.date.timeIntervalSince(b.date) / (halfLife * 86400))
            let amount = before - after
            if a.date >= week {
                recentDuration += duration
                if amount > 0 { hasRecentUse = true }
            }
            observations.append((weekend / hours, amount / hours, hours * decay))
            elapsed += duration
            weightedDuration += duration * decay
            weight += hours * decay
            weightedUse += amount * decay
            weekendWeight += weekend * decay
        }
        // Older history can refine an estimate but cannot establish current usage on its own.
        guard recentDuration >= 48 * 3600, hasRecentUse, weightedUse.isFinite else { return nil }
        dailyUse = weightedUse * 86400 / weightedDuration
        if left == 0 {
            depletion = last.date
            return
        }
        let mean = weightedUse / weight
        let share = weekendWeight / weight
        var covariance = 0.0, variance = 0.0
        for sample in observations {
            let delta = sample.share - share
            covariance += sample.weight * delta * (sample.rate - mean)
            variance += sample.weight * delta * delta
        }
        // Regularize sparse weekends with 12 hours of evidence for equal rates.
        let difference = elapsed >= 7 * 86400 ? covariance / (variance + 12) : 0
        var day = calendar.startOfDay(for: last.date)
        // Bound work for unusually large balances or nearly idle meters.
        for _ in 0..<366 {
            let supply = kind.supply(on: day, calendar: calendar)
            let start = max(last.date, supply.start)
            let rate = max(0, mean + difference * ((calendar.isDateInWeekend(day) ? 1 : 0) - share))
            let available = max(0, supply.end.timeIntervalSince(start))
            let amount = rate * available / 3600
            if rate > 0, available > 0, left <= amount + amount.ulp * 8 {
                depletion = start.addingTimeInterval(min(available, left / rate * 3600))
                return
            }
            left -= amount
            day.addTimeInterval(86400)
        }
        depletion = day.addingTimeInterval(left / dailyUse * 86400)
    }
}
