#if os(iOS)
import ActivityKit
import BackgroundTasks
import Foundation
import WUSTFoundation

enum LaundryLiveActivities {
    typealias LaundryActivity = Activity<LaundryActivityAttributes>

    /// 「设置 › 自动实时活动」开关，默认开启
    nonisolated static let autoStartKey = "laundryLiveActivityAutoStart"
    static var autoStart: Bool {
        UserDefaults.standard.object(forKey: autoStartKey) == nil ? true : UserDefaults.standard.bool(forKey: autoStartKey)
    }

    static var enabled: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    private static var ongoing: [LaundryActivity] {
        LaundryActivity.activities.filter { $0.activityState == .active || $0.activityState == .stale }
    }

    private static let reviewOrderID = "fiveeggs-review-washer"
    private static let completionDisplayDuration: TimeInterval = 120
    private static var completionDismissals: [String: Task<Void, Never>] = [:]

    nonisolated static let refreshID = "top.listfx.FiveEggs.laundry.refresh"

    static func nextForegroundCheck(for ids: Set<String>) -> TimeInterval {
        let now = Date.now
        return ongoing.reduce(20.0) { delay, activity in
            let state = activity.content.state
            guard ids.contains(activity.attributes.orderID), !state.confirmedFinished else { return delay }
            let remaining = state.estimatedEnd.timeIntervalSince(now)
            return min(delay, foregroundDelay(remaining: remaining, stillRunning: state.stillRunning == true))
        }
    }

    static func foregroundDelay(remaining: TimeInterval, stillRunning: Bool) -> TimeInterval {
        if stillRunning { return 1 }
        if remaining <= 0 { return 2 }
        // Wake at the start of the final ten seconds and at the estimate itself.
        if remaining > 10 { return min(20, max(1, remaining - 10)) }
        return min(2, max(0.25, remaining))
    }

    static func scheduleRefresh(afterCheck: Bool = false) {
        let ids = trackedOrderIDs
        let now = Date.now
        let dates = ongoing.filter { ids.contains($0.attributes.orderID) }.map {
            let end = $0.content.state.estimatedEnd
            let earlyCheck = end.addingTimeInterval(-60)
            if earlyCheck > now { return earlyCheck }
            // Entering the background in the final minute needs an immediate request.
            // Once checked, wait for the estimate instead of resubmitting immediately.
            if !afterCheck { return now }
            return end > now ? end : now.addingTimeInterval(60)
        }
        guard let earliest = dates.min() else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: refreshID)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: refreshID)
        request.earliestBeginDate = earliest
        try? BGTaskScheduler.shared.submit(request)
    }

    static var trackedOrderIDs: Set<String> {
        Set(ongoing.filter {
            $0.attributes.orderID != reviewOrderID && !$0.content.state.confirmedFinished
        }.map(\.attributes.orderID))
    }

    static func startReviewDemo(until end: Date) async throws {
        let content = ActivityContent(state: LaundryActivityAttributes.ContentState(
            estimatedEnd: end, confirmedFinished: false
        ), staleDate: end)
        if let existing = ongoing.first(where: { $0.attributes.orderID == reviewOrderID }) {
            await existing.update(content)
        } else {
            _ = try LaundryActivity.request(
                attributes: .init(orderID: reviewOrderID, washer: String(localized: "示例 洗衣机 08"), shop: String(localized: "演示洗衣房")),
                content: content, pushType: nil
            )
        }
    }

    static func stopReviewDemo() async { await stop(reviewOrderID) }

    static func watchTimers(for ids: Set<String>) -> [WatchSnapshot.Washer]? {
        guard !ids.isEmpty else { return nil }
        return ongoing.filter { ids.contains($0.attributes.orderID) && !$0.content.state.confirmedFinished }.map {
            WatchSnapshot.Washer(name: $0.attributes.washer, location: $0.attributes.shop,
                                 estimatedEnd: $0.content.state.estimatedEnd)
        }
    }

    private static func logCountdown(_ event: String, _ snapshot: LaundryOrderSnapshot, previous: Date?) {
        #if DEBUG
        let now = Date.now
        let sample = snapshot.remainingSeconds.map { String($0) } ?? "unknown"
        let current = snapshot.remainingSeconds(at: now).map { String($0) } ?? "unknown"
        let serverEnd = snapshot.estimatedCompletionTime?.ISO8601Format() ?? "unknown"
        let end = snapshot.estimatedEnd?.ISO8601Format() ?? "unknown"
        var line = "washer timer \(event): observed=\(snapshot.observedAt.ISO8601Format()), sampleSec=\(sample), nowSec=\(current), serverEnd=\(serverEnd), estimatedEnd=\(end)"
        if let previous {
            line += ", previousSec=\(Int(previous.timeIntervalSince(now).rounded()))"
            if let next = snapshot.estimatedEnd {
                line += ", deltaSec=\(Int(next.timeIntervalSince(previous).rounded()))"
            }
        }
        LaundryDiagnostics.record(line)
        #endif
    }

    static func start(_ snapshot: LaundryOrderSnapshot) async throws {
        guard snapshot.order.isRunningWasher, let end = snapshot.estimatedEnd, end > .now else { return }
        try await start(id: snapshot.order.id, washer: snapshot.order.machineName ?? String(localized: "洗衣机"),
                        shop: snapshot.order.shopName ?? String(localized: "物联网设备"), end: end, snapshot: snapshot)
    }

    static func start(_ order: UJingOrder, version: Date) async throws {
        guard let end = order.estimatedEndTime, end > .now else { return }
        try await start(id: order.activityID(version: version), washer: order.machineTitle,
                        shop: order.storeName ?? "U净", end: end)
    }

    private static func start(id: String, washer: String, shop: String, end: Date,
                              snapshot: LaundryOrderSnapshot? = nil) async throws {
        let content = ActivityContent(state: LaundryActivityAttributes.ContentState(
            estimatedEnd: end, confirmedFinished: false
        ), staleDate: end)
        if let existing = ongoing.first(where: { $0.attributes.orderID == id }) {
            guard !existing.content.state.confirmedFinished else { return }
            if let snapshot { logCountdown("restart", snapshot, previous: existing.content.state.estimatedEnd) }
            await existing.update(content)
        } else {
            if let snapshot { logCountdown("request", snapshot, previous: nil) }
            _ = try LaundryActivity.request(attributes: LaundryActivityAttributes(orderID: id, washer: washer, shop: shop),
                                            content: content, pushType: nil)
        }
    }

    static func reconcile(_ snapshots: [LaundryOrderSnapshot], only id: String? = nil) async {
        for activity in ongoing where activity.attributes.orderID != reviewOrderID
            && !UJingOrder.isActivity(activity.attributes.orderID)
            && !activity.content.state.confirmedFinished && completionDismissals[activity.id] == nil
            && (id == nil || activity.attributes.orderID == id) {
            if let snapshot = snapshots.first(where: { $0.order.id == activity.attributes.orderID }) {
                let previous = activity.content.state.estimatedEnd
                if snapshot.remainingSeconds == 0 {
                    logCountdown("still running", snapshot, previous: previous)
                    // A fresh device query still reports running after the estimate.
                    let state = LaundryActivityAttributes.ContentState(
                        estimatedEnd: snapshot.observedAt, confirmedFinished: false, stillRunning: true
                    )
                    await activity.update(ActivityContent(state: state, staleDate: snapshot.observedAt.addingTimeInterval(45)))
                } else if let end = snapshot.estimatedEnd {
                    let next = ActivityContent(state: LaundryActivityAttributes.ContentState(
                        estimatedEnd: end, confirmedFinished: false
                    ), staleDate: end)
                    if activity.content.state.stillRunning == true || abs(next.state.estimatedEnd.timeIntervalSince(activity.content.state.estimatedEnd)) >= 2 {
                        logCountdown("adjust", snapshot, previous: previous)
                        await activity.update(next)
                    } else if id == nil || snapshot.observedAt.timeIntervalSinceNow > -2 {
                        // Skip repeated monitor cache hits between fresh observations.
                        logCountdown("unchanged", snapshot, previous: previous)
                    }
                } else {
                    logCountdown("missing estimate", snapshot, previous: previous)
                }
            } else if id != nil {
                // A missing list entry alone cannot confirm completion.
                let completion = ActivityContent(state: LaundryActivityAttributes.ContentState(
                    estimatedEnd: .now, confirmedFinished: true
                ), staleDate: nil)
                let offset = completion.state.estimatedEnd.timeIntervalSince(activity.content.state.estimatedEnd)
                LaundryDiagnostics.record("washer timer finish confirmed: offsetSec=\(Int(offset.rounded()))")
                // Reserve this completion before yielding to a concurrent order refresh.
                scheduleCompletionDismissal(for: activity, completedAt: completion.state.estimatedEnd)
                await activity.update(completion, alertConfiguration: AlertConfiguration(
                    title: "洗衣完成", body: "请及时取衣。", sound: .default
                ))
            }
        }
    }

    static func resumeCompletionDismissals() {
        for activity in ongoing where activity.content.state.confirmedFinished {
            scheduleCompletionDismissal(for: activity, completedAt: activity.content.state.estimatedEnd)
        }
    }

    private static func scheduleCompletionDismissal(for activity: LaundryActivity, completedAt: Date) {
        let id = activity.id
        guard completionDismissals[id] == nil else { return }
        let deadline = completedAt.addingTimeInterval(completionDisplayDuration)
        completionDismissals[id] = Task {
            let remaining = max(0, deadline.timeIntervalSinceNow)
            do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            guard !Task.isCancelled else { return }
            await activity.end(activity.content, dismissalPolicy: .after(completedAt.addingTimeInterval(300)))
            completionDismissals[id] = nil
        }
    }

    static func stopPangguai() async {
        for activity in LaundryActivity.activities where !UJingOrder.isActivity(activity.attributes.orderID) {
            await stop(activity.attributes.orderID)
        }
    }

    static func stop(_ id: String? = nil) async {
        for activity in LaundryActivity.activities where id == nil || activity.attributes.orderID == id {
            completionDismissals.removeValue(forKey: activity.id)?.cancel()
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
#endif
