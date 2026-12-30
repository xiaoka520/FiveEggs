#if os(iOS)
import Testing
import Foundation
@testable import FiveEggs

@MainActor
struct WaterPollingTests {
    @Test func activeThenIdle() async {
        var samples = [ContinuousClock.Instant]()
        await WaterUsagePolling.run(every: WaterUsagePolling.drinkingWater) {
            samples.append(.now)
            return samples.count == 1
        }
        #expect(samples.count == 2)
        #expect(WaterUsagePolling.drinkingWater == .seconds(1))
        #expect(WaterUsagePolling.shower == .seconds(3))
        if samples.count == 2 { #expect(samples[0].duration(to: samples[1]) >= .milliseconds(990)) }
    }

    @Test func cancellationStopsPolling() async {
        var calls = 0
        let task = Task {
            await WaterUsagePolling.run(every: WaterUsagePolling.drinkingWater) {
                calls += 1
                return calls < 2
            }
        }
        while calls == 0 { await Task.yield() }
        task.cancel()
        await task.value
        #expect(calls == 1)
    }
}
#endif
