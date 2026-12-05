import ActivityKit
import SwiftUI
import WidgetKit

@main
struct LaundryLiveWidget: Widget {
    private let laundryURL = URL(string: "fiveeggs-widget://laundry")!

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LaundryActivityAttributes.self) { context in
            ActivityLayout(attributes: context.attributes) { compact in
                countdown(context, compact: compact)
            }
            .widgetURL(laundryURL)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(context.attributes.washer, systemImage: "washer")
                }
                DynamicIslandExpandedRegion(.trailing) {
                    countdown(context, compact: false).monospacedDigit()
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(context.attributes.shop).font(.caption).foregroundStyle(.secondary)
                }
            } compactLeading: {
                Image(systemName: "washer.fill")
            } compactTrailing: {
                countdown(context, compact: true).monospacedDigit().frame(maxWidth: 51)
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
                    Text(attributes.washer).font(.headline).lineLimit(1)
                    if family != .small {
                        Text(attributes.shop).font(.caption).foregroundStyle(.secondary)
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
    private func countdown(_ context: ActivityViewContext<LaundryActivityAttributes>, compact: Bool) -> some View {
        if context.state.confirmedFinished {
            Text(compact ? "结束" : "订单已结束")
        } else if context.isStale || context.state.estimatedEnd <= .now {
            Text(compact ? "待确认" : "预计时间已到")
        } else {
            Text(timerInterval: Date.now...max(.now, context.state.estimatedEnd), countsDown: true, showsHours: false)
                .multilineTextAlignment(.trailing)
                .accessibilityLabel("预计剩余时间")
        }
    }
}
