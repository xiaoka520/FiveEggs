import SwiftUI
import WUSTFoundation

protocol ElectricityChoice: Hashable, Identifiable {
    var name: String { get }
    var address: String { get }
    var kind: CampusElectricityLocation.Kind { get }
    var isMeter: Bool { get }
}

extension CampusElectricityLocation: ElectricityChoice {}

private extension CampusElectricityLocation.Kind {
    var title: LocalizedStringKey {
        switch self {
        case .bigArea: "大区"
        case .area: "校区"
        case .building: "楼栋"
        case .unit: "单元"
        case .level: "楼层"
        case .room: "房间"
        case .subArea: "电表"
        }
    }
}

struct MeterSelection<Location: ElectricityChoice> {
    private(set) var paths: [[Location]] = []
    var full: Bool { paths.count >= 2 }
    var primary: Location? { paths.first?.last }
    var additional: [Location]? { paths.count == 2 ? paths[1] : nil }

    init(defaultPath: [Location] = [], additional: [Location]? = nil) {
        guard defaultPath.last?.isMeter == true else { return }
        paths = [defaultPath]
        if let additional, let extra = additional.last, extra.isMeter, number(of: extra) == nil {
            paths.append(additional)
        }
    }

    mutating func swap() {
        if full { paths.swapAt(0, 1) }
    }

    func number(of item: Location) -> Int? {
        paths.firstIndex { $0.last?.id == item.id }.map { $0 + 1 }
    }

    mutating func toggle(_ path: [Location]) {
        guard let item = path.last, item.isMeter else { return }
        if let number = number(of: item) {
            paths.remove(at: number - 1)
        } else if !full {
            paths.append(path)
        }
    }
}

struct ElectricityPicker<Location: ElectricityChoice>: View {
    let load: (Location?) async throws -> [Location]
    let select: (MeterSelection<Location>, Location?) -> Void
    let original: Location?
    var isDemo = false
    @State private var confirming = false
    private var changesDefault: Bool { draft.primary?.id != original?.id }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(macOS)
    @ScaledMetric private var maximumHeight: CGFloat = 490
    #endif
    @State private var path: [Location]
    @State private var destination: [Location]
    @State private var choices: [Location] = []
    @State private var loading = true
    @State private var showProgress = false
    @State private var pageOpacity = 1.0
    @Environment(\.toolReauthenticate) private var reauthenticate
    @State private var failure: Error?
    @State private var empty = false
    @State private var retry = false
    @State private var draft: MeterSelection<Location>

    init(selection: MeterSelection<Location>, isDemo: Bool, load: @escaping (Location?) async throws -> [Location],
         select: @escaping (MeterSelection<Location>, Location?) -> Void) {
        original = selection.primary
        self.isDemo = isDemo
        self.load = load
        self.select = select
        _draft = State(initialValue: selection)
        let start = selection.paths.last.map { Array($0.dropLast()) } ?? []
        _path = State(initialValue: start)
        _destination = State(initialValue: start)
    }

    var body: some View {
        ContentSizedSheet(resizeAnimation: reduceMotion ? nil : .smooth(duration: 0.26)) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let parent = path.last {
                        HStack(spacing: 10) {
                            Button { destination = Array(path.dropLast()) } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "chevron.backward")
                                    Text(parent.address).multilineTextAlignment(.leading)
                                }
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .accessibilityLabel("上一级")
                            .accessibilityIdentifier("card.parent")
                            if let room = path.lastIndex(where: { $0.kind == .room }) {
                                Button("另选房间") { destination = Array(path.prefix(room)) }
                                    .fixedSize()
                                    .frame(minHeight: 44)
                                    .accessibilityIdentifier("card.anotherRoom")
                            }
                        }
                        .font(.subheadline.weight(.medium))
                        .buttonStyle(.borderless)
                    }
                    HStack(alignment: .center, spacing: 12) {
                        Text(isDemo ? "1 号为默认电表，演示操作不会修改学校绑定。" : "学校只绑定 1 号电表，2 号可通过 iCloud 同步。")
                            .font(.footnote).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        if draft.full {
                            Button("交换顺序") {
                                withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { draft.swap() }
                            }
                            .font(.subheadline)
                            .buttonStyle(.borderless)
                            .fixedSize()
                            .accessibilityIdentifier("card.swap")
                        }
                    }
                    .frame(minHeight: 44)
                    ForEach(draft.paths, id: \.self) { selected in
                        if selected.dropLast().last?.id != path.last?.id, let item = selected.last,
                           let number = draft.number(of: item) {
                            Button { toggle(selected) } label: {
                                HStack {
                                    MeterNumber(number: number)
                                    Text(item.address).font(.subheadline).multilineTextAlignment(.leading)
                                    Spacer()
                                    Image(systemName: "xmark.circle.fill")
                                }
                                .padding(12)
                                .background(.tint.opacity(0.1), in: .rect(cornerRadius: 12))
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("移除 \(item.address)")
                            .accessibilityValue(Text("\(number)"))
                        }
                    }
                    if let failure {
                        ToolIssueView(error: failure, compact: !choices.isEmpty,
                                      reauthenticate: { reauthenticate() }, retry: { retry.toggle() })
                    } else if empty {
                        HStack {
                            Text("暂无可选房间").foregroundStyle(.secondary)
                            Button("重试") { retry.toggle() }
                        }
                    }
                    if !choices.isEmpty {
                        ElectricityLevel(choices: choices, draft: draft) { item in
                            if item.isMeter { toggle(path + [item]) }
                            else if destination == path + [item] { retry.toggle() }
                            else { destination = path + [item] }
                        }
                        .id(path.last)
                        .opacity(pageOpacity)
                    } else if failure == nil && !empty {
                        ProgressView("正在加载房间信息").frame(maxWidth: .infinity, minHeight: 88)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 18)
            }
            .allowsHitTesting(!loading)
            .task(id: loading) {
                guard loading, !choices.isEmpty else { return }
                try? await Task.sleep(for: .milliseconds(220))
                if !Task.isCancelled { showProgress = true }
            }
            .overlay {
                if loading && showProgress {
                    ProgressView().padding(12).background(.regularMaterial, in: .circle)
                        .accessibilityLabel("正在加载房间信息")
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: showProgress)
            .task(id: Request(path: destination, retry: retry)) { await loadPage(destination) }
            .scrollBounceBehavior(.basedOnSize)
            .background(AppPaletteBackground())
            .alert(isDemo ? "更换演示默认电表？" : "保存学校默认电表？", isPresented: $confirming) {
                Button("取消", role: .cancel) {}
                Button("设为默认") { select(draft, draft.primary) }
                    .accessibilityIdentifier("card.confirmDefault")
            } message: {
                if let target = draft.primary {
                    if isDemo {
                        Text("将“\(target.address)”排在第一位。演示操作不会修改学校绑定。")
                    } else {
                        Text("保存第一块电表会将学校默认电表更改为“\(target.address)”。第二块不会绑定。")
                    }
                }
            }
            .navigationTitle("选择电表")
            .fiveEggsSheetTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        if changesDefault { confirming = true }
                        else { select(draft, nil) }
                    }
                        .disabled(draft.paths.isEmpty || loading)
                        .accessibilityIdentifier("card.done")
                }
            }
        }
        #if os(macOS)
        .frame(width: 440)
        .frame(maxHeight: maximumHeight)
        .presentationSizing(.fitted)
        #endif
    }

    private func toggle(_ selected: [Location]) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
            draft.toggle(selected)
        }
    }

    private struct Request: Equatable {
        let path: [Location]
        let retry: Bool
    }

    // Keep the visible path, list and search field together until the new page is ready.
    private func loadPage(_ target: [Location]) async {
        guard !Task.isCancelled else { return }
        failure = nil
        empty = false
        pageOpacity = 1
        showProgress = false
        loading = target != path || choices.isEmpty
        guard loading else { return }
        defer {
            if !Task.isCancelled {
                showProgress = false
                loading = false
            }
        }
        do {
            let items = try await load(target.last)
            guard !Task.isCancelled else { return }
            guard !items.isEmpty else {
                empty = true
                return
            }
            // Fade the list only. Measuring both old and new rows during a layout
            // transition can leave the sheet pinned to the previous list's height.
            if !reduceMotion && !choices.isEmpty {
                withAnimation(.easeOut(duration: 0.08)) { pageOpacity = 0.35 }
                try await Task.sleep(for: .milliseconds(80))
            }
            choices = items
            path = target
            withAnimation(reduceMotion ? nil : .easeIn(duration: 0.14)) { pageOpacity = 1 }
        } catch {
            guard !Task.isCancelled else { return }
            pageOpacity = 1
            failure = campusReadCancelled(error) ? CancellationError() : error
        }
    }
}

private struct ElectricityLevel<Location: ElectricityChoice>: View {
    let choices: [Location]
    let draft: MeterSelection<Location>
    let choose: (Location) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var search = ""
    @FocusState private var searching: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let first = choices.first {
                HStack {
                    Text(first.kind.title).font(.headline)
                    Spacer()
                    Text("\(draft.paths.count) / 2").font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .contentTransition(reduceMotion ? .identity : .numericText(value: Double(draft.paths.count)))
                }
            }
            if choices.count > 10 {
                searchBar
            }
            let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
            let filtered = query.isEmpty ? choices : choices.filter { $0.name.localizedStandardContains(query) }
            LazyVStack(spacing: 0) {
                if filtered.isEmpty { Text("没有匹配的选项").foregroundStyle(.secondary).padding() }
                ForEach(filtered, id: \.self) { item in
                    if item != filtered.first { Divider().padding(.leading, 16) }
                    row(item)
                }
            }
            .background(Color.fiveEggsSecondarySystemGroupedBackground, in: .rect(cornerRadius: 18))
            .frame(minHeight: choices.count > 10 ? 300 : nil, alignment: .top)
        }
    }

    private var searchBar: some View {
        let prompt: LocalizedStringKey = choices.first?.kind == .room ? "搜索房间号" : "搜索当前列表"
        return HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .font(.body.weight(.medium))
                .foregroundStyle(searching ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .accessibilityHidden(true)
            TextField(prompt, text: $search)
                .textFieldStyle(.plain)
                .focused($searching)
                .fiveEggsNoCapitalization()
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { searching = false }
                .accessibilityIdentifier("card.roomSearch")
            if !search.isEmpty {
                Button {
                    search = ""
                    searching = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
                .accessibilityIdentifier("card.clearSearch")
                .transition(.opacity)
            }
        }
        .padding(.leading, 15)
        .padding(.trailing, search.isEmpty ? 15 : 0)
        .frame(minHeight: 44)
        .background(Color.fiveEggsTertiarySystemFill, in: Capsule())
        .overlay {
            Capsule().strokeBorder(.tint, lineWidth: 1.5)
                .opacity(searching ? 1 : 0)
                .allowsHitTesting(false)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: searching)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: search.isEmpty)
    }

    private func row(_ item: Location) -> some View {
        let number = item.isMeter ? draft.number(of: item) : nil
        let selected = number != nil
        let unavailable = item.isMeter && !selected && draft.full
        return Button { choose(item) } label: {
            HStack(spacing: 12) {
                if item.isMeter {
                    let style = MeterStyle(item.address)
                    Image(systemName: style.symbol).foregroundStyle(style.color)
                        .frame(width: 32, height: 32)
                        .background(style.color.opacity(0.13), in: .circle)
                }
                Text(item.name)
                Spacer()
                if !item.isMeter {
                    Image(systemName: "chevron.forward").font(.footnote).foregroundStyle(.tertiary)
                } else {
                    MeterNumber(number: number)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(unavailable)
        .opacity(unavailable ? 0.5 : 1)
        .accessibilityLabel(item.name)
        .accessibilityValue(Text(number.map { String($0) } ?? ""))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct MeterNumber: View {
    let number: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: number.map { "\($0).circle.fill" } ?? "circle")
            .font(.title3)
            .foregroundStyle(number == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.tint))
            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
    }
}

struct DefaultMeterBadge: View {
    var body: some View {
        Text("默认").font(.caption.weight(.semibold))
            .foregroundStyle(.tint)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(.tint.opacity(0.12), in: Capsule())
            .fixedSize()
    }
}

struct ReviewCampusCard: View {
    enum Choice: ElectricityChoice {
        case campus, dorm, room(Int), light(Int), cooling(Int), general(Int)
        var id: Self { self }

        var name: String {
            switch self {
            case .campus: "示例校区"
            case .dorm: "示例宿舍"
            case .room(let number): String(number)
            case .light: "照明"
            case .cooling: "空调"
            case .general: "综合用电"
            }
        }
        var address: String {
            switch self {
            case .campus: name
            case .dorm: Choice.campus.name + " " + name
            case .room: Choice.dorm.address + " " + name
            case .light(let number), .cooling(let number), .general(let number):
                Choice.room(number).address + " " + name
            }
        }
        var kind: CampusElectricityLocation.Kind {
            switch self {
            case .campus: .area
            case .dorm: .building
            case .room: .room
            case .light, .cooling, .general: .subArea
            }
        }
        var isMeter: Bool { kind == .subArea }
    }

    @State private var selection = MeterSelection<Choice>(defaultPath: [.campus, .dorm, .room(302), .light(302)])

    var body: some View {
        let selected = selection.paths.compactMap(\.last)
        let meters = selected.map { choice in
            var meter = CampusCardResult.Meter(address: choice.address, price: 0.58, loading: false)
            switch choice {
            case .cooling:
                meter.quantity = 20
                meter.balance = 11.60
            case .general:
                meter.quantity = 55
                meter.balance = 31.90
            default:
                meter.quantity = 42.6
                meter.estimate = 24.71
            }
            return meter
        }
        CampusCardSummary(result: .init(card: 68.50, meters: meters), selection: selection, isDemo: true, load: { parent in
            switch parent {
            case nil: [.campus]
            case .campus: [.dorm]
            case .dorm: (301...320).map(Choice.room)
            case .room(let number): number.isMultiple(of: 2) ? [.light(number), .cooling(number)] : [.general(number)]
            case .light, .cooling, .general: []
            }
        }, select: { meters, _ in selection = meters })
    }
}
