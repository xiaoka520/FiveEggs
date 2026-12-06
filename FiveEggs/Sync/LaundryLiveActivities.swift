#if os(iOS)
import ActivityKit
import Foundation
import WUSTFoundation

enum LaundryLiveActivities {
    typealias LaundryActivity = Activity<LaundryActivityAttributes>

    /// 「设置 › 自动实时活动」开关，默认开启
    static let autoStartKey = "laundryLiveActivityAutoStart"
    static var autoStart: Bool {
        UserDefaults.standard.object(forKey: autoStartKey) == nil ? true : UserDefaults.standard.bool(forKey: autoStartKey)
    }

    static var enabled: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    private static var ongoing: [LaundryActivity] {
        LaundryActivity.activities.filter { $0.activityState == .active || $0.activityState == .stale }
    }

    private static let reviewOrderID = "fiveeggs-review-washer"

    static var trackedOrderIDs: Set<String> {
        Set(ongoing.map(\.attributes.orderID).filter { $0 != reviewOrderID })
    }

    static func startReviewDemo(until end: Date) async throws {
        let content = ActivityContent(state: LaundryActivityAttributes.ContentState(
            estimatedEnd: end, confirmedFinished: false
        ), staleDate: end)
        if let existing = ongoing.first(where: { $0.attributes.orderID == reviewOrderID }) {
            await existing.update(content)
        } else {
            _ = try LaundryActivity.request(
                attributes: .init(orderID: reviewOrderID, washer: "示例 · 洗衣机 08", shop: "演示洗衣房"),
                content: content, pushType: nil
            )
        }
    }

    static func stopReviewDemo() async { await stop(reviewOrderID) }

    static func watchTimers(for ids: Set<String>) -> [WatchSnapshot.Washer]? {
        guard !ids.isEmpty else { return nil }
        return ongoing.filter { ids.contains($0.attributes.orderID) }.map {
            WatchSnapshot.Washer(name: $0.attributes.washer, location: $0.attributes.shop,
                                 estimatedEnd: $0.content.state.estimatedEnd)
        }
    }

    static func start(_ snapshot: LaundryOrderSnapshot) async throws {
        guard snapshot.order.isRunningWasher, let end = snapshot.estimatedEnd, end > .now else { return }
        let content = ActivityContent(state: LaundryActivityAttributes.ContentState(
            estimatedEnd: end, confirmedFinished: false
        ), staleDate: end)
        if let existing = ongoing.first(where: { $0.attributes.orderID == snapshot.order.id }) {
            await existing.update(content)
        } else {
            _ = try LaundryActivity.request(
                attributes: LaundryActivityAttributes(orderID: snapshot.order.id,
                                                       washer: snapshot.order.machineName ?? "洗衣机",
                                                       shop: snapshot.order.shopName ?? "物联网设备"),
                content: content, pushType: nil
            )
        }
    }

    static func reconcile(_ snapshots: [LaundryOrderSnapshot], only id: String? = nil) async {
        for activity in ongoing where activity.attributes.orderID != reviewOrderID
            && (id == nil || activity.attributes.orderID == id) {
            if let snapshot = snapshots.first(where: { $0.order.id == activity.attributes.orderID }) {
                if let end = snapshot.estimatedEnd {
                    let next = ActivityContent(state: LaundryActivityAttributes.ContentState(
                        estimatedEnd: end, confirmedFinished: false
                    ), staleDate: end)
                    if abs(next.state.estimatedEnd.timeIntervalSince(activity.content.state.estimatedEnd)) >= 2 {
                        await activity.update(next)
                    }
                }
            } else {
                await activity.end(ActivityContent(state: LaundryActivityAttributes.ContentState(
                    estimatedEnd: .now, confirmedFinished: true
                ), staleDate: nil), dismissalPolicy: .after(.now.addingTimeInterval(300)))
            }
        }
    }

    static func stop(_ id: String? = nil) async {
        for activity in LaundryActivity.activities where id == nil || activity.attributes.orderID == id {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
#endif
