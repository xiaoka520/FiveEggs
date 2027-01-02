import ActivityKit
import SwiftUI
import WidgetKit

@main
struct LaundryLiveWidget: Widget {
    private let laundryURL = URL(string: "fiveeggs-widget://laundry")!
    private let expandedSideContentOffset: CGFloat = 14

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LaundryActivityAttributes.self) { context in
            ActivityLayout(attributes: context.attributes) { compact in
                countdown(context, compact: compact)
            }
            .widgetURL(laundryURL)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(context.attributes.washer, systemImage: "washer").privacySensitive()
                        .offset(y: expandedSideContentOffset)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    islandStatus(context, compact: false)
                        .monospacedDigit()
                        .offset(y: expandedSideContentOffset)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 2) {
                        if context.state.confirmedFinished {
                            Text("洗衣完成，请及时取衣").font(.subheadline.weight(.semibold))
                        }
                        Text(context.attributes.shop).privacySensitive().font(.caption).foregroundStyle(.secondary)
                    }
                }
            } compactLeading: {
                Image(systemName: "washer.fill")
            } compactTrailing: {
                islandStatus(context, compact: true).monospacedDigit().frame(maxWidth: 51)
            } minimal: {
                Image(systemName: "washer.fill")
            }
            .widgetURL(laundryURL)
        }
        .supplementalActivityFamilies([.small])
    }

    private struct ActivityLayout<Countdown: View>: View {
        @Environment(\.activityFamily) private var family
        let attributes: LaundryActivityAttributes
        @ViewBuilder let countdown: (Bool) -> Countdown

        var body: some View {
            HStack(spacing: family == .small ? 8 : 14) {
                Image(systemName: "washer.fill")
                    .font(family == .small ? .body : .title2)
                    .foregroundStyle(.teal)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(attributes.washer).privacySensitive().font(.headline).lineLimit(1)
                    if family != .small {
                        Text(attributes.shop).privacySensitive().font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                countdown(family == .small)
                    .font(family == .small ? .headline.monospacedDigit() : .title2.monospacedDigit().weight(.semibold))
            }
            .padding(family == .small ? 10 : 16)
        }
    }

    @ViewBuilder
    private func islandStatus(_ context: ActivityViewContext<LaundryActivityAttributes>, compact: Bool) -> some View {
        if context.state.confirmedFinished {
            Image(systemName: "checkmark")
                .accessibilityLabel("订单已结束")
        } else {
            countdown(context, compact: compact)
        }
    }

    @ViewBuilder
    private func countdown(_ context: ActivityViewContext<LaundryActivityAttributes>, compact: Bool) -> some View {
        if context.state.confirmedFinished {
            Text(compact ? "结束" : "订单已结束")
        } else if context.state.stillRunning == true && !context.isStale {
            Text("洗涤中")
        } else if context.isStale || context.state.estimatedEnd <= .now {
            Text(compact ? "待更新" : "点按查看洗衣状态")
        } else {
            Text(timerInterval: Date.now...max(.now, context.state.estimatedEnd), countsDown: true, showsHours: false)
                .multilineTextAlignment(.trailing)
                .accessibilityLabel("预计剩余时间")
        }
    }
}

#if DEBUG
private let previewLaundry = LaundryActivityAttributes(
    orderID: "preview",
    washer: String(localized: "南楼 9-1"),
    shop: String(localized: "武汉科技大学黄家湖洗衣机")
)

#Preview("灵动岛 紧凑", as: .dynamicIsland(.compact), using: previewLaundry) {
    LaundryLiveWidget()
} contentStates: {
    LaundryActivityAttributes.ContentState(estimatedEnd: .now.addingTimeInterval(12 * 60), confirmedFinished: false)
    LaundryActivityAttributes.ContentState(estimatedEnd: .now, confirmedFinished: true)
}

#Preview("灵动岛 展开", as: .dynamicIsland(.expanded), using: previewLaundry) {
    LaundryLiveWidget()
} contentStates: {
    LaundryActivityAttributes.ContentState(estimatedEnd: .now.addingTimeInterval(12 * 60), confirmedFinished: false)
    LaundryActivityAttributes.ContentState(estimatedEnd: .now, confirmedFinished: true)
}
#endif
