import Charts
import SwiftUI
import WUSTFoundation

struct CardServiceLinks: View {
    let session: CampusCardSession
    enum Destination: Int, CaseIterable, Identifiable {
        case transactions, payments, recovery
        var id: Int { rawValue }
        var title: LocalizedStringKey {
            switch self {
            case .transactions: "余额明细"
            case .payments: "支付设置"
            case .recovery: "失物招领"
            }
        }
        var symbol: String {
            switch self {
            case .transactions: "list.bullet.rectangle"
            case .payments: "slider.horizontal.3"
            case .recovery: "person.text.rectangle"
            }
        }
    }
    @State private var destination: Destination?
    var body: some View {
        HStack(alignment: .top) {
            ForEach(Destination.allCases) { item in
                Button {
                    destination = item
                } label: {
                    VStack(spacing: 8) {
                        SettingsIcon(item.symbol, tint: item == .transactions ? .teal : item == .payments ? .blue : .orange)
                        Text(item.title).font(.subheadline.weight(.medium))
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 14).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .background(Color.fiveEggsSecondarySystemGroupedBackground, in: .rect(cornerRadius: 18))
        .sheet(item: $destination) { item in
            NavigationStack {
                Group {
                    switch item {
                    case .transactions: CardLedger(session: session)
                    case .payments: CardPayments(session: session)
                    case .recovery: CardRecovery(session: session)
                    }
                }
                .navigationTitle(item.title)
                .fiveEggsSheetTitle()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { destination = nil }.disabled(session.submittingCardChange)
                    }
                }
            }
            .privacySensitive()
            .interactiveDismissDisabled(session.submittingCardChange)
            #if os(macOS)
            .frame(minWidth: 500, minHeight: 570)
            #endif
        }
    }
}

private func yuan(_ value: Decimal?) -> String {
    value?.formatted(.currency(code: "CNY")) ?? "—"
}

private struct CardReadFailure: View {
    let retry: () -> Void
    var body: some View {
        VStack(spacing: 10) {
            Text("查询失败，请稍后重试").foregroundStyle(.secondary)
            Button("重试", action: retry)
        }.frame(maxWidth: .infinity)
    }
}

struct CardLedger: View {
    let session: CampusCardSession
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }
    private enum Mode { case ledger, monthly }
    private struct Query: Equatable {
        var account = 0
        var type = 0
        var start = CardLedger.calendar.dateInterval(of: .month, for: .now)!.start
        var end = CardLedger.calendar.startOfDay(for: .now)
        var mode = Mode.ledger
        var windowEnd = CardLedger.calendar.dateInterval(of: .month, for: .now)!.start
        var page = 1
        var reload = UUID()

        func matches(_ other: Query) -> Bool {
            var copy = self
            copy.reload = other.reload
            return copy == other
        }
    }
    @State private var query = Query()
    @State private var displayed: Query?
    @State private var filters: CampusCardBalanceFilters?
    @State private var result: CampusCardTransactionPage?
    @State private var selectedMonth = CardLedger.calendar.dateInterval(of: .month, for: .now)!.start
    @State private var summaries: [Date: CardMonthlySummary] = [:]
    @State private var missing: Set<Date> = []
    @State private var months: [Date] = []
    @State private var failed = false
    @State private var loading = true
    private func filter<T>(_ key: WritableKeyPath<Query,T>) -> Binding<T> {
        Binding(get: { query[keyPath: key] }, set: {
            var next = query
            next[keyPath: key] = $0
            next.page = 1
            if next != query { query = next }
        })
    }

    var body: some View {
        List {
            Picker("余额明细", selection: filter(\.mode)) {
                Text("收支明细").tag(Mode.ledger)
                Text("月度统计").tag(Mode.monthly)
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            Section {
                if let filters {
                    let accounts = filters.accounts
                    let types = filters.tradeTypes
                    if !accounts.isEmpty {
                        Picker("账户", selection: filter(\.account)) {
                            ForEach(accounts.indices, id: \.self) { i in
                                Text(accounts[i].name + "  " + yuan(accounts[i].balance)).tag(i)
                            }
                        }
                    }
                    if !types.isEmpty {
                        Picker("交易类型", selection: filter(\.type)) {
                            ForEach(types.indices, id: \.self) { i in Text(types[i].name).tag(i) }
                        }
                    }
                }
                if query.mode == .monthly {
                    HStack {
                        monthButton(-1)
                        Spacer()
                        Text(selectedMonth, format: .dateTime.year().month(.wide)).font(.headline)
                        Spacer()
                        monthButton(1).disabled(Self.calendar.isDate(selectedMonth, equalTo: .now, toGranularity: .month))
                    }.buttonStyle(.borderless)
                } else {
                    DatePicker("开始日期", selection: filter(\.start), in: ...query.end, displayedComponents: .date)
                    DatePicker("结束日期", selection: filter(\.end), in: query.start..., displayedComponents: .date)
                }
            }
            let current = displayed?.matches(query) == true
            if failed && !loading {
                CardReadFailure { query.reload = UUID() }
            }
            if !current {
                if loading || !failed {
                    Text("—").font(.title2.bold()).frame(maxWidth: .infinity)
                        .accessibilityLabel("正在获取")
                }
            } else if query.mode == .monthly, !months.isEmpty, let filters,
                      filters.tradeTypes.indices.contains(query.type) {
                CardTrend(months: months, summaries: summaries, missing: missing,
                          topUp: CardMonthlySummary.isTopUp(filters.tradeTypes[query.type].name),
                          retry: { query.reload = UUID() }, selected: $selectedMonth)
            } else if let result {
                Section {
                    ForEach(result.records.indices, id: \.self) { i in
                        let row = result.records[i]
                        NavigationLink {
                            CardReceipt(row: row)
                        } label: {
                            LedgerEntry(row: row)
                        }
                    }
                    if result.records.isEmpty { Text("暂无余额明细").foregroundStyle(.secondary) }
                } header: { Text("共 \(result.totalCount) 条").rollingValue() }
                if result.hasMore || result.page > 1 {
                    HStack {
                        Button("上一页") { query.page -= 1 }.disabled(query.page <= 1)
                        Spacer()
                        Text("第 \(result.page) 页")
                        Spacer()
                        Button("下一页") { query.page += 1 }.disabled(!result.hasMore)
                    }.buttonStyle(.borderless)
                }
            } else {
                Text("暂无可选账户或交易类型")
            }
        }
        .environment(\.calendar, Self.calendar)
        .environment(\.timeZone, Self.calendar.timeZone)
        .task(id: query) { [query] in await load(query) }
        .onChange(of: session.generation) { _, _ in
            summaries = [:]
            months = []
            displayed = nil
            filters = nil
            query = Query()
            selectedMonth = query.windowEnd
        }
    }

    private func monthButton(_ step: Int) -> some View {
        Button {
            if let date = Self.calendar.date(byAdding: .month, value: step, to: selectedMonth), date <= .now {
                selectedMonth = date
                if date > query.windowEnd {
                    query.windowEnd = date
                } else if let start = Self.calendar.date(byAdding: .month, value: -5, to: query.windowEnd), date < start {
                    query.windowEnd = Self.calendar.date(byAdding: .month, value: 5, to: date)!
                }
            }
        } label: {
            Image(systemName: step < 0 ? "chevron.left" : "chevron.right")
                .frame(width: 44, height: 40).contentShape(Rectangle())
        }.accessibilityLabel(step < 0 ? Text("上个月") : Text("下个月"))
    }

    private func load(_ q: Query) async {
        loading = true
        failed = false
        defer { if query == q { loading = false } }
        do {
            if filters == nil {
                let options = try await session.cardRequestValue { try await $0.balanceFilters() }
                guard query == q else { return }
                filters = options
            }
            guard let filters, filters.accounts.indices.contains(q.account),
                  filters.tradeTypes.indices.contains(q.type) else {
                guard query == q else { return }
                displayed = q
                result = nil
                months = []
                return
            }
            let trade = filters.tradeTypes[q.type]
            func fetch(_ number: Int, dates: ClosedRange<Date>) async throws -> CampusCardTransactionPage {
                try await session.cardRequestValue {
                    try await $0.balanceTransactions(account: filters.accounts[q.account], type: trade,
                                                     in: dates, page: number, pageSize: q.mode == .ledger ? 10 : 50)
                }
            }
            func monthly(_ month: Date, at now: Date) async throws -> CardMonthlySummary {
                let range = CardMonthlySummary.range(for: month, now: now)
                return try await CardMonthlySummary.load(tradeName: trade.name) { page in
                    try await fetch(page, dates: range)
                }
            }
            switch q.mode {
            case .monthly:
                let generation = session.generation
                let scope = CardMonthCache.Scope(card: session.account, account: filters.accounts[q.account].code,
                                                 trade: trade.code, topUp: CardMonthlySummary.isTopUp(trade.name))
                var cache = CardMonthCache(studentID: session.studentID, scope: scope)
                months = CardMonthlySummary.months(ending: q.windowEnd)
                summaries = Dictionary(uniqueKeysWithValues: months.compactMap { month in
                    cache.summary(for: month).map { (month, $0) }
                })
                missing = []
                result = nil
                displayed = q
                let priority = selectedMonth
                let order = [priority] + months.reversed().filter { $0 != priority }
                let pending = order.filter { cache.needsFetch($0) }
                for (index, month) in pending.enumerated() {
                    guard query == q, generation == session.generation, !Task.isCancelled else { return }
                    do {
                        let start = Date.now
                        let summary = try await monthly(month, at: start)
                        guard query == q, generation == session.generation, !Task.isCancelled else { return }
                        if summaries[month] != summary {
                            summaries[month] = summary
                        }
                        try? cache.save(summary, for: month, requestedAt: start)
                    } catch {
                        guard query == q, generation == session.generation, !Task.isCancelled else { return }
                        if session.expired || session.closed {
                            missing.formUnion(pending[index...])
                            return
                        }
                        missing.insert(month)
                    }
                }
            case .ledger:
                let page = try await fetch(q.page, dates: q.start...q.end)
                guard query == q, !Task.isCancelled else { return }
                result = page
            }
            displayed = q
        } catch {
            if query == q && !Task.isCancelled { failed = true }
        }
    }
}

enum CardDebitCategory: String, CaseIterable, Codable {
    case food, shopping, utilities, laundry, transport, printing, medical, other

    private var keywords: [String] {
        switch self {
        case .food: ["食堂", "餐厅", "餐饮", "饭堂", "快餐", "小吃", "咖啡", "奶茶", "面馆", "早餐"]
        case .shopping: ["超市", "便利店", "商店", "购物", "小卖部", "售货机"]
        case .utilities: ["水费", "电费", "热水", "开水", "饮水", "淋浴", "浴室"]
        case .laundry: ["洗衣", "烘干", "U净"]
        case .transport: ["校车", "公交", "交通费", "停车费", "摆渡车"]
        case .printing: ["打印", "复印", "文印"]
        case .medical: ["医院", "医务室", "门诊", "药房", "药店"]
        case .other: []
        }
    }

    var style: (title: LocalizedStringKey, icon: String, color: Color) {
        switch self {
        case .food: ("餐饮", "fork.knife", .orange)
        case .shopping: ("购物", "bag.fill", .purple)
        case .utilities: ("水电", "drop.fill", .blue)
        case .laundry: ("洗衣饮水", "washer.fill", .cyan)
        case .transport: ("交通", "bus.fill", .indigo)
        case .printing: ("文印", "printer.fill", .teal)
        case .medical: ("医疗", "cross.fill", .pink)
        case .other: ("其他", "ellipsis", .secondary)
        }
    }

    static func classify(amount: Decimal, summary: String?, merchant: String) -> Self? {
        guard amount < 0 else { return nil }
        for text in [summary ?? "", merchant] {
            let name = text.filter { !$0.isWhitespace }.uppercased()
            if let category = allCases.first(where: { $0.keywords.contains(where: name.contains) }) {
                return category
            }
        }
        return .other
    }
}

private extension CampusCardTransaction {
    var debitCategory: CardDebitCategory? {
        .classify(amount: amount, summary: summary, merchant: merchantName)
    }
}

/// Only aggregate figures are stored, separately from the synchronizable card login.
struct CardMonthCache {
    struct Scope: Codable, Equatable {
        let card: String
        let account: String
        let trade: String
        let topUp: Bool
    }

    private struct Entry: Codable {
        let scope: Scope
        let month: Date
        let summary: CardMonthlySummary
        let complete: Bool
    }

    static func item(for studentID: String) -> LearningItem {
        LearningItem(service: "campusCard.months.v1", studentID: studentID, cloud: false)
    }

    private let item: LearningItem
    private let scope: Scope
    private var entries: [Entry]

    init(studentID: String, scope: Scope) {
        item = Self.item(for: studentID)
        self.scope = scope
        if let data = try? item.read(), let saved = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = saved
        } else {
            entries = []
        }
    }

    func summary(for month: Date) -> CardMonthlySummary? {
        entries.first { $0.scope == scope && $0.month == month }?.summary
    }

    func needsFetch(_ month: Date) -> Bool {
        !entries.contains { $0.scope == scope && $0.month == month && $0.complete }
    }

    mutating func save(_ summary: CardMonthlySummary, for month: Date, requestedAt: Date) throws {
        let complete = CardLedger.calendar.dateInterval(of: .month, for: month)!.end <= requestedAt
        let entry = Entry(scope: scope, month: month, summary: summary, complete: complete)
        entries.removeAll { $0.scope == scope && $0.month == month }
        entries.insert(entry, at: 0)
        entries = Array(entries.prefix(60))
        try item.write(JSONEncoder().encode(entries))
    }
}

struct CardMonthlySummary: Codable, Equatable {
    let isTopUp: Bool
    private(set) var total: Decimal = 0
    private(set) var amounts: [CardDebitCategory: Decimal] = [:]
    private(set) var count = 0
    private(set) var maximum: Decimal?
    var average: Decimal? { count > 0 ? total / Decimal(count) : nil }

    static func months(ending date: Date) -> [Date] {
        let calendar = CardLedger.calendar
        let start = calendar.dateInterval(of: .month, for: date)!.start
        return (-5...0).compactMap { calendar.date(byAdding: .month, value: $0, to: start) }
    }

    func dailyAverage(for month: Date, now: Date = .now) -> Decimal {
        let end = Self.range(for: month, now: now).upperBound
        return total / Decimal(CardLedger.calendar.component(.day, from: end))
    }

    func change(from previous: Self, month: Date, now: Date = .now) -> Decimal? {
        guard previous.total > 0, !CardLedger.calendar.isDate(month, equalTo: now, toGranularity: .month)
        else { return nil }
        return (total - previous.total) / previous.total
    }

    static func isTopUp(_ name: String) -> Bool {
        name.trimmingCharacters(in: .whitespacesAndNewlines) == "充值"
    }

    var categories: [CardDebitCategory] {
        CardDebitCategory.allCases.filter { amounts[$0] != nil }
            .sorted { amounts[$0, default: 0] > amounts[$1, default: 0] }
    }

    static func range(for month: Date, now: Date = .now) -> ClosedRange<Date> {
        let interval = CardLedger.calendar.dateInterval(of: .month, for: month)!
        return interval.start...max(interval.start, min(now, interval.end.addingTimeInterval(-1)))
    }

    static func load(tradeName: String, page: (Int) async throws -> CampusCardTransactionPage) async throws -> Self {
        var monthlySummary = Self(isTopUp: isTopUp(tradeName))
        var expected: Int?
        var received = 0
        var number = 1
        while true {
            try Task.checkCancellation()
            let batch = try await page(number)
            if let expected, expected != batch.totalCount { throw CampusCardError.invalidResponse }
            expected = batch.totalCount
            received += batch.records.count
            guard received <= batch.totalCount else { throw CampusCardError.invalidResponse }
            for row in batch.records {
                if monthlySummary.isTopUp {
                    guard row.amount > 0 else { continue }
                    monthlySummary.total += row.amount
                } else {
                    guard let category = row.debitCategory else { continue }
                    monthlySummary.amounts[category, default: 0] -= row.amount
                    monthlySummary.total -= row.amount
                }
                monthlySummary.maximum = max(monthlySummary.maximum ?? 0, abs(row.amount))
                monthlySummary.count += 1
            }
            if received == batch.totalCount { return monthlySummary }
            guard batch.hasMore, !batch.records.isEmpty else { throw CampusCardError.invalidResponse }
            number += 1
        }
    }
}

private struct CardTrend: View {
    let months: [Date]
    let summaries: [Date: CardMonthlySummary]
    let missing: Set<Date>
    let topUp: Bool
    let retry: () -> Void
    @Binding var selected: Date
    @Environment(\.appPalette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var tint: Color { palette.accent(in: colorScheme, contrast: contrast) }

    var body: some View {
        let summary = summaries[selected]
        let peak = summaries.values.map(\.total).max() ?? 0
        Section {
            VStack(spacing: 16) {
                HStack {
                    Text(topUp ? "月充值" : "月支出").font(.subheadline).foregroundStyle(.secondary)
                    Text(yuan(summary?.total)).rollingValue().font(.title2.bold().monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.65)
                    Spacer()
                    if let summary {
                        Text("\(summary.count) 笔").rollingValue().font(.subheadline.weight(.medium))
                            .foregroundStyle(tint).padding(.horizontal, 10).padding(.vertical, 5)
                            .background(tint.opacity(0.12), in: Capsule())
                    }
                }
                HStack(alignment: .bottom, spacing: 3) {
                    ForEach(months, id: \.self) { month in
                        bar(month, peak: peak)
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: summaries)
                Divider()
                if let summary, summary.count > 0 {
                    HStack(spacing: 4) {
                        metric(topUp ? "日均充值" : "日均支出", summary.dailyAverage(for: selected))
                        metric("平均每笔", summary.average)
                        metric("单笔最高", summary.maximum)
                    }
                } else if summary != nil {
                    Text(topUp ? "本月暂无充值" : "本月暂无支出").foregroundStyle(.secondary)
                } else {
                    Text(missing.contains(selected) ? "该月数据未获取" : "正在获取")
                        .foregroundStyle(.secondary).frame(height: 48)
                }
            }.padding(.vertical, 6)
            if !missing.isEmpty {
                Button(missing.contains(where: { summaries[$0] != nil }) ? "部分月份未更新，点按重试" : "重新获取缺失月份", action: retry)
            }
        }
        if let summary, !summary.isTopUp, summary.count > 0 {
            MonthlySummaryView(monthlySummary: summary, month: selected)
        }
        Section {
            ForEach(months.reversed(), id: \.self) { month in
                Button { selected = month } label: {
                    HStack {
                        Text(month, format: .dateTime.year().month(.defaultDigits))
                        Spacer()
                        Text(yuan(summaries[month]?.total)).rollingValue().fontWeight(.semibold)
                        change(month).frame(minWidth: 76, alignment: .trailing)
                        Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(tint)
                            .opacity(selected == month ? 1 : 0)
                    }.monospacedDigit().padding(.vertical, 4).contentShape(Rectangle())
                }.buttonStyle(.plain)
                .accessibilityAddTraits(selected == month ? .isSelected : [])
            }
        } header: {
            HStack {
                Text(topUp ? "每月充值" : "每月支出")
                Spacer()
                Text("较上月").padding(.trailing, 20)
            }
        } footer: {
            Text("本月统计截至今天，环比仅比较完整月份。点按月份查看月度统计。")
        }
    }

    private func metric(_ label: LocalizedStringKey, _ amount: Decimal?) -> some View {
        VStack(spacing: 5) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(yuan(amount)).rollingValue().font(.subheadline.bold().monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.6)
        }.frame(maxWidth: .infinity)
    }

    private func bar(_ month: Date, peak: Decimal) -> some View {
        let amount = summaries[month]?.total
        let fraction = peak > 0 ? NSDecimalNumber(decimal: (amount ?? 0) / peak).doubleValue : 0
        let active = selected == month
        return Button { selected = month } label: {
            VStack(spacing: 7) {
                ZStack(alignment: .bottom) {
                    if amount != nil {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(tint.opacity(active ? 1 : 0.32).gradient)
                            .frame(width: 28, height: max(2, 96 * fraction))
                    } else {
                        Text(missing.contains(month) ? "—" : "…").foregroundStyle(.secondary)
                    }
                }.frame(height: 96, alignment: .bottom)
                Text(month, format: .dateTime.month(.abbreviated))
                    .font(.caption.weight(active ? .bold : .regular))
                    .foregroundStyle(active ? tint : Color.secondary)
            }.frame(maxWidth: .infinity).contentShape(Rectangle())
        }.buttonStyle(.plain)
        .accessibilityValue(Text(yuan(amount)))
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func change(_ month: Date) -> Text {
        guard let current = summaries[month],
              let previous = CardLedger.calendar.date(byAdding: .month, value: -1, to: month),
              let baseline = summaries[previous],
              let ratio = current.change(from: baseline, month: month) else {
            return Text("—").foregroundStyle(.secondary)
        }
        return Text(ratio, format: .percent.precision(.fractionLength(0...1)).sign(strategy: .always(includingZero: false)))
            .foregroundStyle(.secondary)
    }
}

private struct MonthlySummaryView: View {
    let monthlySummary: CardMonthlySummary
    let month: Date
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let total = monthlySummary.total
        let categories = monthlySummary.categories
        Section {
            Chart(categories, id: \.self) { category in
                SectorMark(
                    angle: .value("金额", NSDecimalNumber(decimal: monthlySummary.amounts[category, default: 0]).doubleValue),
                    innerRadius: .ratio(0.76), angularInset: categories.count > 1 ? 1.5 : 0
                )
                .cornerRadius(5)
                .foregroundStyle(category.style.color)
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: monthlySummary.amounts)
            .frame(height: 202)
            .accessibilityHidden(true)
            .overlay {
                VStack(spacing: 5) {
                    Text(month, format: .dateTime.year().month(.wide)).font(.subheadline).foregroundStyle(.secondary)
                    Text(yuan(total)).rollingValue().font(.title2.bold().monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.55)
                    Text("\(monthlySummary.count) 笔").rollingValue().font(.caption).foregroundStyle(.secondary)
                }.frame(width: 132)
            }
            .padding(.vertical, 12)
            .listRowSeparator(.hidden)
            ForEach(categories, id: \.self) { category in
                let style = category.style
                let amount = monthlySummary.amounts[category, default: 0]
                HStack(spacing: 10) {
                    Image(systemName: style.icon).foregroundStyle(style.color)
                        .frame(width: 32, height: 32)
                        .background(style.color.opacity(0.12), in: Circle())
                    Text(style.title)
                    Spacer()
                    Text(amount / total, format: .percent.precision(.fractionLength(0...1))).rollingValue()
                        .foregroundStyle(.secondary).font(.subheadline)
                    Text(yuan(amount)).rollingValue().fontWeight(.semibold)
                }.monospacedDigit().padding(.vertical, 2)
            }
        } footer: {
            Text("仅统计所选账户和交易类型的扣款，充值和退款入账不计入。")
        }
    }
}

private struct LedgerEntry: View {
    let row: CampusCardTransaction

    var body: some View {
        let style = row.debitCategory?.style
        let tint = style?.color ?? (row.amount > 0 ? Color.green : .secondary)
        HStack(spacing: 12) {
            Image(systemName: style?.icon ?? (row.amount > 0 ? "arrow.down.left" : "minus"))
                .font(.subheadline.bold())
                .foregroundStyle(tint)
                .frame(width: 36, height: 36)
                .background(tint.opacity(0.12), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(row.merchantName).font(.headline)
                HStack(spacing: 6) {
                    if let style { Text(style.title).foregroundStyle(style.color) }
                    if row.isDelayed == true { Text("延时扣款").foregroundStyle(.orange) }
                }.font(.caption.weight(.medium))
                Text(row.date).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 5) {
                Text((row.amount > 0 ? "+" : "") + yuan(row.amount)).bold()
                    .foregroundStyle(row.amount > 0 ? Color.green : .primary)
                Text("余额 \(yuan(row.balance))").font(.caption).foregroundStyle(.secondary)
            }.monospacedDigit().layoutPriority(1)
        }.padding(.vertical, 4)
    }
}

private struct CardReceipt: View {
    let row: CampusCardTransaction
    var body: some View {
        Form {
            Section {
                Text(yuan(row.amount)).font(.largeTitle.bold()).monospacedDigit()
                Text(row.merchantName)
            }
            Section {
                if let category = row.debitCategory {
                    LabeledContent("扣款分类") {
                        Label(category.style.title, systemImage: category.style.icon)
                            .foregroundStyle(category.style.color)
                    }
                }
                LabeledContent("交易时间", value: row.date)
                if let summary = row.summary { LabeledContent("交易科目", value: summary) }
                if let time = row.createdAt { LabeledContent("创建时间", value: time) }
                if let id = row.transactionID { LabeledContent("交易单号", value: id).textSelection(.enabled) }
                if let delayed = row.isDelayed { LabeledContent("延时扣款", value: delayed ? String(localized: "是") : String(localized: "否")) }
                LabeledContent("交易后余额", value: yuan(row.balance))
            }
        }.formStyle(.grouped).navigationTitle("交易详情")
    }
}

struct CardPayments: View {
    let session: CampusCardSession
    @State private var faceEnabled: Bool?
    @State private var cardLimits: [CampusCardPaymentCard: CampusCardPaymentLimits] = [:]
    @State private var readFailed = false
    @State private var updating: Change?
    @State private var retries: [CampusCardPaymentCard?: Change] = [:]
    @State private var password = ""
    @State private var confirmation: LocalizedStringKey?
    @State private var loading = true
    @State private var messages: [CampusCardPaymentCard?: LocalizedStringKey] = [:]
    @State private var physical = LimitDraft()
    @State private var virtual = LimitDraft()
    @State private var request: Change?
    @State private var editing: CampusCardPaymentCard?

    private enum Change {
        var card: CampusCardPaymentCard? {
            if case let .limit(card, _, _) = self { return card }
            return nil
        }

        case face(Bool)
        case limit(CampusCardPaymentCard, Decimal, Decimal)
    }

    struct LimitDraft: Equatable {
        var single = ""
        var daily = ""
        init(_ limits: CampusCardPaymentLimits? = nil) {
            if let limits {
                single = NSDecimalNumber(decimal: limits.perTransaction).stringValue
                daily = NSDecimalNumber(decimal: limits.daily).stringValue
            }
        }
        static func amount(_ input: String) -> Decimal? {
            let normalized = input.replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")
            guard normalized.count <= 30, normalized.wholeMatch(of: /[0-9]+(?:\.[0-9]{1,2})?/) != nil else { return nil }
            return Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX"))
        }
    }

    var body: some View {
        Form {
            if loading {
                ProgressView().frame(maxWidth: .infinity)
            } else if readFailed {
                CardReadFailure { Task { await read() } }
            } else {
                if let enabled = faceEnabled {
                    Section {
                        Toggle(isOn: Binding(get: { enabled }, set: { newValue in
                            guard updating == nil else { return }
                            password = ""
                            request = .face(newValue)
                            confirmation = newValue ? "确认开启人脸支付？" : "确认关闭人脸支付？"
                        })) {
                            HStack {
                                IconLabel("人脸支付", symbol: "faceid", tint: .green)
                                if case .face = updating { ProgressView().controlSize(.small) }
                            }
                        }
                        .disabled(editing != nil || retries[nil] != nil)
                    } footer: { feedback(for: nil) }
                }
                if let value = cardLimits[.physical] {
                    limits("实体卡", .physical, value, $physical)
                }
                if let value = cardLimits[.virtual] {
                    limits("虚拟卡", .virtual, value, $virtual)
                }
                if faceEnabled == nil && cardLimits.isEmpty {
                    Text("暂无可用的支付设置")
                }
            }
        }
        .formStyle(.grouped)
        .allowsHitTesting(updating == nil)
        .task { if loading { await read() } }
        .onChange(of: password) { _, value in
            let digits = CampusCardLogin.passwordInput(value)
            if digits != value { password = digits }
        }
        .alert(confirmation ?? "", isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } })) {
            if case .face(true) = request {
                SecureField("校园卡密码", text: $password)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                    .privacySensitive()
            }
            Button("取消", role: .cancel) { password = "" }
            Button("确认修改") {
                guard let request, !loading, updating == nil, !needsPassword || validPassword else { return }
                let secret: String
                if case .face(true) = request { secret = password } else { secret = "" }
                let generation = session.generation
                password = ""
                updating = request
                messages[request.card] = nil
                Task {
                    defer { updating = nil }
                    guard session.generation == generation else { return }
                    await change(request, password: secret)
                }
            }
            .disabled(needsPassword && !validPassword)
        } message: {
            if needsPassword { Text("请输入 6 位数字校园卡密码，仅用于本次验证。") }
            if case let .limit(_, single, daily) = request {
                Text("单次限额 \(yuan(single))，每日限额 \(yuan(daily))。")
            }
        }
    }

    private var validPassword: Bool { CampusCardLogin.isValidPassword(password) }

    private var needsPassword: Bool {
        if case .face(true) = request { return true }
        return false
    }

    private func limits(_ title: LocalizedStringKey, _ card: CampusCardPaymentCard,
                        _ value: CampusCardPaymentLimits, _ draft: Binding<LimitDraft>) -> some View {
        let single = LimitDraft.amount(draft.wrappedValue.single)
        let daily = LimitDraft.amount(draft.wrappedValue.daily)
        let active = editing == card
        let tint = card == .physical ? Color.blue : Color.teal
        return Section {
            HStack {
                IconLabel(title, symbol: card == .physical ? "creditcard.fill" : "qrcode", tint: tint)
                    .font(.headline)
                if updating?.card == card { ProgressView().controlSize(.small) }
                Spacer()
                Button(active ? "取消" : "修改限额") {
                    guard updating == nil else { return }
                    draft.wrappedValue = LimitDraft(value)
                    editing = active ? nil : card
                }
                .buttonStyle(.borderless)
                .disabled((editing != nil && !active) || retries[card] != nil)
            }
            if active {
                Group {
                    LabeledContent("单次限额（元）") { TextField("单次限额", text: draft.single) }
                    LabeledContent("每日限额（元）") { TextField("每日限额", text: draft.daily) }
                }
                .multilineTextAlignment(.trailing)
                #if os(iOS)
                .keyboardType(.decimalPad)
                #endif
                Button("保存限额") {
                    guard let single, let daily else { return }
                    request = .limit(card, single, daily)
                    confirmation = card == .physical ? "确认修改实体卡限额？" : "确认修改虚拟卡限额？"
                }
                .disabled(single == nil || daily == nil || (single == value.perTransaction && daily == value.daily))
            } else {
                HStack(spacing: 16) {
                    amountLabel("单次限额", value.perTransaction)
                    Divider()
                    amountLabel("每日限额", value.daily)
                }.padding(.vertical, 8)
            }
        } footer: {
            feedback(for: card)
            if active && (single == nil || daily == nil) { Text("请输入非负金额，最多两位小数。") }
        }
    }

    private func amountLabel(_ title: LocalizedStringKey, _ value: Decimal) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Text(yuan(value)).rollingValue().font(.title3.bold()).minimumScaleFactor(0.75)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func feedback(for card: CampusCardPaymentCard?) -> some View {
        if let retry = retries[card] {
            HStack {
                Text("未能核对修改结果，仍显示原设置。")
                Button("重试") {
                    guard updating == nil else { return }
                    updating = retry
                    Task {
                        defer { updating = nil }
                        await verify(retry)
                    }
                }
            }
        } else if let message = messages[card] {
            Text(message)
        }
    }

    private func read() async {
        loading = true
        defer { loading = false }
        do {
            let latest = try await session.cardRequestValue { try await $0.paymentSettings() }
            readFailed = false
            faceEnabled = latest.facePayEnabled
            cardLimits[.physical] = latest.physicalCard
            cardLimits[.virtual] = latest.virtualCard
        } catch { readFailed = true }
    }

    private func change(_ action: Change, password: String) async {
        do {
            try await session.submitCardChange { client in
                switch action {
                case .face(true): try await client.enableFacePay(password: password)
                case .face(false): try await client.disableFacePay()
                case let .limit(card, single, daily):
                    try await client.updatePaymentLimits(for: card, perTransaction: single, daily: daily)
                }
            }
        } catch CampusCardError.passwordCheckFailed {
            messages[action.card] = "校园卡密码验证未通过"
            return
        } catch is CancellationError {
            return
        } catch {
            // A transport failure can occur after the server has applied the change.
        }
        await verify(action)
    }

    private func verify(_ action: Change) async {
        do {
            let matches: Bool
            switch action {
            case let .face(on):
                faceEnabled = try await session.cardRequestValue { try await $0.facePayEnabled() }
                matches = faceEnabled == on
            case let .limit(card, single, daily):
                let latest = try await session.cardRequestValue { try await $0.paymentLimits(for: card) }
                cardLimits[card] = latest
                matches = latest?.perTransaction == single && latest?.daily == daily
            }
            retries[action.card] = nil
            messages[action.card] = matches ? "支付设置已更新" : "修改结果未确认，请核对学校当前设置。"
        } catch {
            retries[action.card] = action
        }
        if editing == action.card { editing = nil }
    }
}

struct CardRecovery: View {
    let session: CampusCardSession
    private enum Mode { case lost, register, records }
    @State private var mode = Mode.lost
    @State private var notices: [CampusCardRecoveryNotice] = []
    @State private var records: [CampusCardPickupRecord] = []
    @State private var loading = true
    @State private var failed = false
    @State private var confirming = false
    @State private var draft = Registration()
    @State private var result: LocalizedStringKey?
    @State private var refresh = UUID()

    struct Registration {
        var owner = ""
        var number = ""
        var address = ""
        var phone = ""
        var valid: Bool {
            [(owner,30), (number,30), (address,40), (phone,11)].allSatisfy { text, maxLength in
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                return !trimmed.isEmpty && trimmed.utf16.count <= maxLength
            }
        }
    }

    private enum Field { case owner, number, address, phone }
    @FocusState private var focus: Field?

    var body: some View {
        VStack(spacing: 0) {
            Picker("失物招领", selection: $mode) {
                Text("丢卡查询").tag(Mode.lost)
                Text("捡卡登记").tag(Mode.register)
                Text("捡卡记录").tag(Mode.records)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            if mode == .register {
                registration
            } else if loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if failed {
                CardReadFailure { refresh = UUID() }.frame(maxHeight: .infinity)
            } else if mode == .lost {
                if notices.isEmpty {
                    ContentUnavailableView("暂无本人领卡通知", systemImage: "person.text.rectangle")
                } else {
                    Form {
                        ForEach(notices.indices, id: \.self) { i in
                            let item = notices[i]
                            Section {
                                HStack(spacing: 14) {
                                    SettingsIcon("mappin.and.ellipse", tint: .orange)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("领卡地址").font(.caption).foregroundStyle(.secondary)
                                        Text(item.address).font(.headline).textSelection(.enabled)
                                    }
                                }.padding(.vertical, 5)
                                LabeledContent("联系人", value: item.contactName)
                                LabeledContent("联系电话", value: item.phone).monospacedDigit().textSelection(.enabled)
                            } header: { Label(item.publishTime, systemImage: "clock") }
                        }
                    }.formStyle(.grouped)
                }
            } else if records.isEmpty {
                ContentUnavailableView("暂无捡卡记录", systemImage: "tray")
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(records.indices, id: \.self) { i in
                            let item = records[i]
                            HStack(spacing: 12) {
                                SettingsIcon("person.text.rectangle.fill", tint: .teal)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(item.ownerName).font(.headline)
                                    Text(item.ownerID).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(item.publishTime).font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(16)
                            .background(Color.fiveEggsSecondarySystemGroupedBackground, in: .rect(cornerRadius: 18))
                        }
                    }.padding(.horizontal, 20)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if mode == .records, let result {
                Text(result).font(.footnote).foregroundStyle(.secondary).padding()
            }
        }
        .background(AppPaletteBackground())
        .disabled(session.submittingCardChange)
        .onChange(of: mode) { _, _ in
            focus = nil
            loading = true
            refresh = UUID()
        }
        .task(id: refresh) {
            guard mode != .register else { return }
            failed = false
            do {
                if mode == .lost {
                    notices = try await session.cardRequestValue { try await $0.lostCardNotices() }
                } else {
                    records = try await session.cardRequestValue { try await $0.pickupRecords() }
                }
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
            }
            loading = false
        }
        .alert("确认向学校发布？", isPresented: $confirming) {
            Button("取消", role: .cancel) {}
            Button("确认发布") {
                let generation = session.generation
                Task { [draft] in
                    guard session.generation == generation else { return }
                    await publish(draft)
                }
            }
        } message: {
            Text("失主：\(draft.owner)（\(draft.number)）\n领卡地址：\(draft.address)\n联系电话：\(draft.phone)")
        }
    }

    private var registration: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("失主信息").font(.headline)
                    input(.owner, "失主姓名", "person", $draft.owner, 30, next: .number)
                    input(.number, "学工号", "number", $draft.number, 30, next: .address)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text("领卡信息").font(.headline)
                    input(.address, "领卡地址", "mappin.and.ellipse", $draft.address, 40, next: .phone)
                    input(.phone, "联系电话", "phone", $draft.phone, 11, next: nil)
                        #if os(iOS)
                        .keyboardType(.phonePad)
                        #endif
                    Label("失主可看到领卡地址和联系电话。", systemImage: "info.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Button {
                    focus = nil
                    confirming = true
                } label: {
                    Text("发布捡卡信息").font(.headline).frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!draft.valid)
            }
            .padding(20)
        }
        #if !os(visionOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
    }

    private func input(_ field: Field, _ title: LocalizedStringKey, _ icon: String,
                       _ text: Binding<String>, _ limit: Int, next: Field?) -> some View {
        let count = text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count
        return LoginInputRow(systemImage: icon, isFocused: focus == field) {
            TextField(title, text: text)
                .textFieldStyle(.plain)
                .focused($focus, equals: field)
                .fiveEggsNoCapitalization()
                .autocorrectionDisabled()
                .submitLabel(next == nil ? .done : .next)
                .onSubmit { focus = next }
        } accessory: {
            if focus == field || count > limit {
                Text(verbatim: "\(count)/\(limit)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(count > limit ? Color.red : .secondary)
            }
        }
    }

    private func publish(_ item: Registration) async {
        guard item.valid, !session.submittingCardChange else { return }
        do {
            try await session.submitCardChange {
                try await $0.registerFoundCard(ownerName: item.owner, ownerID: item.number,
                                               address: item.address, phone: item.phone)
            }
            draft = Registration()
            result = "捡卡信息已发布"
        } catch {
            result = "发布结果未确认，请先核对捡卡记录，避免重复发布。"
        }
        mode = .records
    }
}
