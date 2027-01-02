#if os(iOS)
import Testing
import Synchronization
import Foundation
@testable import FiveEggs

@MainActor
struct WaterPollingTests {
    @Test func widgetClearFollowsQueuedWrites() async {
        let writes = Mutex<[Bool]>([])
        let publisher = CampusWidgetPublisher { content in writes.withLock { $0.append(content != nil) } }
        let old = CompanionDataSource(reviewTimetable: .demo)
        publisher.setSource(old)
        publisher.republish()
        publisher.setSource(nil)
        old.demoWasherEnd = .now
        await Task.yield()
        #expect(writes.withLock { $0.last } == false)
    }

    @Test func terminalPaymentsDoNotRegress() {
        for previous in [2, 3] {
            for late in [0, 1] {
                #expect(!ShowerSettlementView.acceptsStatus(late, after: previous))
            }
        }
        #expect(!ShowerSettlementView.acceptsStatus(2, after: 3))
        #expect(ShowerSettlementView.acceptsStatus(3, after: 2))
        #expect(ShowerSettlementView.acceptsStatus(3, after: 3))
        #expect(!ShowerSettlementView.isPayable(status: 0, isWasherOrder: false))
        #expect(ShowerSettlementView.isPayable(status: 0, isWasherOrder: true))
        #expect(!ShowerSettlementView.isPayable(status: 3, isWasherOrder: true))
    }

    @Test func activityOwnershipAndExpiredEstimate() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let a = LaundryAccountStorage(studentID: "A", defaults: defaults)
        let b = LaundryAccountStorage(studentID: "B", defaults: defaults)
        let reopened = LaundryAccountStorage(studentID: "A", defaults: defaults)
        #expect(!b.ownsActivity(a.activityOwnerID))
        #expect(reopened.ownsActivity(a.activityOwnerID))
        #expect(!b.ownsActivity(nil))
        #expect(LaundryLiveActivities.foregroundDelay(remaining: 0, stillRunning: true) == 1)
        #expect(LaundryLiveActivities.foregroundDelay(remaining: 0, stillRunning: false) == 2)
    }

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
