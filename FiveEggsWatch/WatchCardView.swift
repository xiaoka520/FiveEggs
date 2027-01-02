import SwiftUI

struct WatchCardView: View {
    let sync: WatchSync

    var body: some View {
        if sync.snapshot?.cardAccess == nil {
            ScrollView {
                Image(systemName: "creditcard").font(.title2).foregroundStyle(.cyan)
                Text("请在 iPhone 登录一卡通并开启一卡通钥匙串同步。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center).padding(.horizontal)
        } else {
            List {
                if let value = sync.reading {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("校园卡余额", systemImage: "creditcard.fill").font(.caption)
                        if let balance = value.balance {
                            Text(balance, format: .currency(code: "CNY"))
                                .font(.title2.bold()).monospacedDigit().privacySensitive()
                                .lineLimit(1).minimumScaleFactor(0.65)
                        } else { Text("暂不可用") }
                    }
                    .listRowBackground(RoundedRectangle(cornerRadius: 16).fill(
                        LinearGradient(colors: [.teal.opacity(0.65), .blue.opacity(0.55)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)))
                    let configured = sync.snapshot?.cardAccess?.meters ?? []
                    if configured.isEmpty {
                        Text("请在 iPhone 设置电表").font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(configured.indices, id: \.self) { index in
                        let bookmark = configured[index]
                        let row = value.meters.first { $0.bookmark == bookmark }
                        VStack(alignment: .leading, spacing: 5) {
                            switch MeterKind(bookmark.address) {
                            case .airConditioner:
                                Label("空调", systemImage: "snowflake").foregroundStyle(.cyan)
                            case .lighting:
                                Label("照明", systemImage: "lightbulb.fill").foregroundStyle(.orange)
                            case .unknown:
                                Label("电表 \(index + 1)", systemImage: "bolt.fill").foregroundStyle(.teal)
                            }
                            if let quantity = row?.quantity {
                                LabeledContent("剩余电量") { Text("\(quantity.formatted()) 度") }
                            }
                            if let row, let amount = row.electricity {
                                LabeledContent(row.estimated ? "预估余额" : "电费余额") {
                                    Text(amount, format: .currency(code: "CNY"))
                                }
                            }
                            if row?.quantity == nil && row?.electricity == nil { Text("暂无电表读数") }
                            if let depletion = row?.depletion {
                                LabeledContent("预计还可用") {
                                    TimelineView(.everyMinute) { context in
                                        Text("\(MeterKind.remainingDays(until: depletion, now: context.date)) 天")
                                    }
                                }
                            }
                        }.font(.footnote).monospacedDigit().minimumScaleFactor(0.75)
                    }
                }
                Section {
                    Button { sync.refreshCard(manual: true) } label: {
                        if sync.cardBusy { ProgressView() }
                        else { Label("刷新", systemImage: "arrow.clockwise") }
                    }.disabled(sync.cardBusy)
                } footer: {
                    if sync.cardFailed { Text("刷新失败，请检查网络或连接 iPhone。") }
                    if let date = sync.reading?.date {
                        Text("同步于 \(date.formatted(date: .abbreviated, time: .shortened))")
                    }
                }
            }
        }
    }
}
