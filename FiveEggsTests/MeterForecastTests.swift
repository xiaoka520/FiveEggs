import Foundation
import Testing
@testable import FiveEggs

struct MeterForecastTests {
    private func date(_ month: Int, _ day: Int, _ hour: Int = 0, year: Int = 2026) -> Date {
        MeterSample.calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func readings(_ end: Date, _ values: [Double]) -> [MeterSample] {
        values.enumerated().map { i, value in
            MeterSample(date: end.addingTimeInterval(Double(i + 1 - values.count) * 86400),
                        quantity: value, balance: nil)
        }
    }

    @Test func winterSupply() {
        let calendar = MeterSample.calendar
        func minutes(_ day: Date) -> Double {
            MeterKind.lighting.supply(on: day, calendar: calendar).duration / 60
        }
        #expect(minutes(date(12, 24)) == 1070)
        #expect(minutes(date(12, 25)) == 1080)
        #expect(minutes(date(12, 26)) == 1440)
        #expect(minutes(date(12, 27)) == 1430)
        #expect(minutes(date(7, 1)) == 1440)
        #expect(minutes(date(2, 18)) == 1070)
        #expect(minutes(date(2, 8, year: 2027)) == 1070)
        #expect(minutes(date(1, 1)) == 1070)
        #expect(minutes(date(5, 4)) == 1070)
        #expect(MeterKind("非空调") == .unknown)
        #expect(MeterKind("空调照明") == .unknown)
    }

    @Test func seasonalChangeKeepsEachNightTogether() {
        let calendar = MeterSample.calendar
        let first = MeterKind.lighting.supply(on: date(5, 12), calendar: calendar)
        let last = MeterKind.lighting.supply(on: date(10, 15), calendar: calendar)
        #expect(first.start == date(5, 12, 6))
        #expect(first.end == date(5, 13))
        #expect(last.start == date(10, 15))
        #expect(last.end == date(10, 16).addingTimeInterval(-600))
    }

    @Test func emptyMeterDuringBlackoutIsAlreadyEmpty() throws {
        let end = date(12, 24, 2)
        let forecast = try #require(MeterForecast(readings(end, [10, 5, 0]), kind: .lighting, now: end))
        #expect(forecast.depletion == end)
        #expect(forecast.reminderDate(now: end) == nil)
    }

    @Test func oldUsageAloneCannotTriggerReminder() {
        let end = date(12, 24)
        let old = readings(date(12, 10), [60, 36, 12])
        let resumed = readings(end, [10])
        #expect(MeterForecast(old + resumed, kind: .airConditioner, now: end) == nil)
        #expect(MeterForecast(old + readings(end, [10, 10, 10]), kind: .airConditioner, now: end) == nil)
        #expect(MeterForecast(old, kind: .airConditioner, now: end) == nil)
    }

    @Test func reminderWindowAndExtendedAbsence() throws {
        let now = date(7, 16, 12)
        // One unit per hour. Only the 48 h window can schedule, at depletion minus 24 h.
        for left in [49.0, 48, 36, 24, 1] {
            let samples = readings(now, [left + 48, left + 24, left])
            let forecast = try #require(MeterForecast(samples, kind: .airConditioner, now: now))
            let expected: Date? = left > 48 ? nil : now.addingTimeInterval(max(2, (left - 24) * 3600))
            #expect(forecast.reminderDate(now: now) == expected)
        }
        let absence = readings(now, [97, 73, 49, 25] + Array(repeating: 25, count: 8))
        #expect(MeterForecast(absence, kind: .airConditioner, now: now) == nil)
        let returned = readings(now, [97, 73, 49] + Array(repeating: 49, count: 8) + [25, 1])
        let resumed = try #require(MeterForecast(returned, kind: .airConditioner, now: now))
        #expect(resumed.reminderDate(now: now) == now.addingTimeInterval(2))
    }

    @Test func overnightDepletion() throws {
        let end = date(12, 24, 23)
        let samples = readings(end, [2260, 1190, 120])
        let forecast = try #require(MeterForecast(samples, kind: MeterKind("照明"), now: end))
        #expect(abs(forecast.depletion.timeIntervalSince(date(12, 25, 7)) - 600) < 1)
        #expect(forecast.reminderDate(now: end) == end.addingTimeInterval(2))
        let ac = try #require(MeterForecast(readings(end, [50, 26, 2]), kind: MeterKind("空调"), now: end))
        #expect(abs(ac.depletion.timeIntervalSince(date(12, 25, 1))) < 1)
    }

    @Test func reminderAndRecharge() throws {
        let end = date(12, 24)
        #expect(MeterForecast(readings(end, [4, 50, 26]), kind: .unknown, now: end) == nil)
        let forecast = try #require(MeterForecast(readings(end, [4, 84, 60, 36]), kind: .unknown, now: end))
        #expect(abs(try #require(forecast.reminderDate(now: end)).timeIntervalSince(end) - 43200) < 1)
        #expect(forecast.reminderDate(now: end.addingTimeInterval(-86400)) == nil)
    }

    @Test func learnsWeekendInEitherDirection() throws {
        let end = date(12, 26)
        for weekend in [12.0, 48.0] {
            var values = [24.0]
            for i in 1...21 {
                let day = MeterSample.start(daysAgo: i, now: end)
                values.append(values.last! + (MeterSample.calendar.isDateInWeekend(day) ? weekend : 24))
            }
            let forecast = try #require(MeterForecast(readings(end, values.reversed()), kind: .airConditioner, now: end))
            let hours = forecast.depletion.timeIntervalSince(end) / 3600
            #expect(weekend > 24 ? hours < 18 : hours > 30)
        }
    }

    @Test func constantLightingPowerAcrossWeekends() throws {
        let end = date(12, 26)
        var values = [720.0]
        for minutes in [1080, 1070, 1070, 1070, 1070, 1430, 1440] + [1080, 1070, 1070, 1070, 1070, 1430, 1440] {
            values.append(values.last! + Double(minutes))
        }
        let forecast = try #require(MeterForecast(readings(end, values.reversed()), kind: .lighting, now: end))
        #expect(abs(forecast.depletion.timeIntervalSince(date(12, 26, 12))) < 1)
    }

    @Test func airConditionerRespondsFasterToRecentIncrease() throws {
        let end = date(7, 1)
        let samples = readings(end, [96, 90, 84, 78, 72, 48, 24])
        let ac = try #require(MeterForecast(samples, kind: .airConditioner, now: end))
        let lighting = try #require(MeterForecast(samples, kind: .lighting, now: end))
        #expect(ac.depletion < lighting.depletion)
        #expect(ac.dailyUse > lighting.dailyUse)
    }
}
