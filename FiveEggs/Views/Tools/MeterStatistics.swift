import Charts
import SwiftUI

struct MeterStatistics: View {
    let samples: [MeterSample]
    let kind: MeterKind
    let color: Color
    var showsForecast = true
    @State private var expanded = false
    @State private var money = false

    var body: some View {
        Divider()
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 12) {
                Picker("统计项目", selection: $money) {
                    Text("剩余电量（度）").tag(false)
                    Text("电费余额（元）").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden()
                Chart(samples, id: \.date) { sample in
                    if let value = money ? sample.balance : sample.quantity {
                        let day = Double(offset(sample.date))
                        RectangleMark(xStart: .value("日期", day - 0.36),
                                xEnd: .value("日期", day + 0.36),
                                yStart: .value("基线", 0.0), yEnd: .value("读数", value))
                            .foregroundStyle(color)
                            .cornerRadius(2)
                            .accessibilityLabel(Text(sample.date, style: .date))
                    }
                }
                .chartXScale(domain: -0.5...29.5)
                .chartXAxis {
                    AxisMarks(values: [0, 7, 14, 21, 29]) { value in
                        AxisValueLabel(centered: false, anchor: value.index == 0 ? .topLeading : (value.index == 4 ? .topTrailing : .top), collisionResolution: .disabled, horizontalSpacing: 0) {
                            if let day = value.as(Int.self) {
                                Text(MeterSample.start(daysAgo: 29 - day), format: .dateTime.month(.defaultDigits).day())
                            }
                        }
                    }
                }
                .frame(height: 150)
                .environment(\.timeZone, MeterSample.calendar.timeZone)
                let now = Date.now
                if showsForecast, let forecast = MeterForecast(samples, kind: kind, now: now) {
                    LabeledContent("近期日均用电") { Text("\(forecast.dailyUse, format: .number.precision(.fractionLength(2))) 度").rollingValue() }
                    LabeledContent("预计还可用") { Text("\(MeterKind.remainingDays(until: forecast.depletion, now: now)) 天").rollingValue() }
                } else if showsForecast {
                    Text("正在积累用电数据，暂无法预测剩余天数。").foregroundStyle(.secondary)
                }
                Text(money ? "每日保留最后一次读数，余额可能由电价估算。" : "每日保留最后一次读数，缺失日期留空。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.top, 10)
        } label: {
            Label("近 30 天统计", systemImage: "chart.bar")
        }
        .font(.subheadline)
    }

    private func offset(_ date: Date) -> Int {
        MeterSample.calendar.dateComponents([.day], from: MeterSample.start(daysAgo: 29), to: date).day ?? 0
    }
}
