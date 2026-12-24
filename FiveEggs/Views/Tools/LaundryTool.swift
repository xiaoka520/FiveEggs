import SwiftUI
import WebKit
import WUSTFoundation

// MARK: - 主页

struct LaundryTool: View {
    let session: LaundrySession
    var previewDevice: LaundryScanDevice? = nil
    var opensScannerOnAppearance = false

    @State private var showsPicker = false
    @State private var showsSignIn = false
    @State private var showsScanner = false
    @State private var handledScanShortcut = false
    @State private var opensScannerAfterSignIn = false
    @State private var refreshCount = 0
    @State private var message: String?

    private var preferences: LaundryPreferences { .shared }

    @ViewBuilder private var sections: some View {
        scanSection
        if previewDevice != nil {
            Section("我的洗衣房") {
                Label("黄家湖 · 学生公寓洗衣房", systemImage: "building.2")
                Text("空闲 4 台 · 共 8 台").foregroundStyle(.secondary)
            }
        } else {
            liveSections
            #if DEBUG
            Section {
                NavigationLink("用机诊断日志") { LaundryDiagnosticsView() }
            }
            #endif
        }
    }

    var body: some View {
        FiveEggsGroupedPage { sections }
        .navigationTitle("饮水洗衣")
        .navigationDestination(isPresented: $showsScanner) {
            LaundryScanView(session: session)
        }
        .toolbar {
            #if os(macOS)
            if previewDevice == nil {
                ToolbarItem(placement: .primaryAction) {
                    Button("刷新洗衣状态", systemImage: "arrow.clockwise") {
                        Task { await refresh() }
                    }
                    .keyboardShortcut("r", modifiers: .command)
                    .help("刷新洗衣房与正在运行的机器")
                }
            }
            #endif
            if previewDevice == nil {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showsPicker = true
                    } label: {
                        Label(preferences.shop == nil ? "选择洗衣房" : "更换洗衣房", systemImage: "mappin.and.ellipse")
                    }
                }
            }
        }
        .task(id: session.credential?.userID) {
            if session.credential != nil { await session.refreshRunning() }
        }
        .task {
            if opensScannerOnAppearance {
                guard !handledScanShortcut else { return }
                handledScanShortcut = true
                if session.credential != nil {
                    showsScanner = true
                } else {
                    opensScannerAfterSignIn = true
                    showsSignIn = true
                }
            } else if previewDevice == nil && preferences.shop == nil && !preferences.hasPromptedForShop {
                preferences.markPrompted()
                showsPicker = true
            }
        }
        .refreshable { await refresh() }
        .onChange(of: session.credential != nil) { _, signedIn in
            if signedIn { showsSignIn = false }
        }
        .sheet(isPresented: $showsPicker) {
            LaundryShopPicker(preferences: preferences)
        }
        .sheet(isPresented: $showsSignIn, onDismiss: {
            guard opensScannerAfterSignIn else { return }
            opensScannerAfterSignIn = false
            showsScanner = session.credential != nil
        }) {
            LaundrySignInSheet(session: session)
        }
        .alert("物联网设备", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好", role: .cancel) { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    @ViewBuilder private var liveSections: some View {
        if session.credential != nil {
            runningSection
        }
        if let selection = preferences.shop {
            LaundryRoomContent(selection: selection, refresh: refreshCount, preferences: preferences)
        } else {
            Section {
                LaundryChooseShopPrompt { showsPicker = true }
            }
        }
        accountSection
    }

    private func refresh() async {
        refreshCount += 1
        await session.refreshRunning()
    }

    private var scanSection: some View {
        Section {
            if let previewDevice {
                NavigationLink {
                    LaundryScanView(example: previewDevice)
                } label: { scanLabel }
            } else if session.credential != nil {
                NavigationLink {
                    LaundryScanView(session: session)
                } label: { scanLabel }
            } else {
                Button { showsSignIn = true } label: { scanLabel }
            }
        }
    }

    private var scanLabel: some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text("扫码用机").font(.headline)
                Text(scanCaption).font(.caption).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: "qrcode.viewfinder").font(.title2).foregroundStyle(.tint)
        }
        .padding(.vertical, 6)
    }

    private var scanCaption: LocalizedStringKey {
        let canScan = session.credential != nil || previewDevice != nil
        #if os(macOS)
        return canScan ? "导入设备二维码，查看价格与订单" : "登录物联网设备账户后导入设备二维码"
        #else
        return canScan ? "查看设备、标价与热水结算" : "登录物联网设备账户后扫描机器二维码"
        #endif
    }

    @ViewBuilder private var runningSection: some View {
        if let running = session.running, !running.isEmpty {
            Section("正在洗衣") {
                ForEach(running, id: \.order.id) { snapshot in
                    LaundryRunningCard(snapshot: snapshot, session: session) { message = $0 }
                }
            }
        } else if session.orderError {
            Section("正在洗衣") {
                Label("订单获取失败，下拉即可重试", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var accountSection: some View {
        if session.credential != nil {
            Section("物联网设备账户") {
                NavigationLink {
                    LaundryOrders(session: session)
                } label: {
                    Label {
                        Text("历史订单")
                    } icon: {
                        Image(systemName: "clock.arrow.circlepath").foregroundStyle(.tint)
                    }
                }
                Button("退出物联网设备账户", role: .destructive) {
                    Task {
                        do {
                            try await session.signOut()
                        } catch {
                            message = String(localized: "退出物联网设备账户失败，请重试。")
                        }
                    }
                }
                #if os(macOS)
                .buttonStyle(.plain)
                .foregroundStyle(.red)
                #endif
            }
        } else {
            Section {
                Button {
                    showsSignIn = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "person.crop.circle")
                            .font(.title2)
                            .foregroundStyle(.tint)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("登录物联网设备账户")
                                .foregroundStyle(.primary)
                            Text("查看正在洗的衣物、剩余时间和历史订单")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
    }
}

@MainActor
enum LaundryDiagnostics {
    #if DEBUG
    private static let key = "laundry.device.diagnostics"

    static var entries: [String] {
        UserDefaults.standard.stringArray(forKey: key) ?? []
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
    #endif

    // Only pass fixed event text and status flags. Never include request or response data.
    static func record(_ event: @autoclosure () -> String) {
        #if DEBUG
        let line = "\(Date.now.ISO8601Format())  \(event())"
        UserDefaults.standard.set(Array((entries + [line]).suffix(200)), forKey: key)
        #endif
    }

    static func failure(_ step: String, _ error: Error) {
        #if DEBUG
        switch error {
        case LaundryQueryError.responseFailure(let reason), LaundryAuthError.responseFailure(let reason):
            record("\(step) failed: \(reason)")
        case LaundryQueryError.rejected(let code):
            record("\(step) failed: service code \(code)")
        case LaundryQueryError.unexpectedStatusCode(let code):
            record("\(step) failed: HTTP \(code)")
        case let error as URLError:
            record("\(step) failed: network code \(error.errorCode)")
        default:
            record("\(step) failed: \(type(of: error))")
        }
        #endif
    }
}

#if DEBUG
private struct LaundryDiagnosticsView: View {
    @State private var entries = LaundryDiagnostics.entries

    var body: some View {
        ScrollView {
            Text(entries.isEmpty ? String(localized: "还没有用机日志。扫码后可回到这里查看。") : entries.joined(separator: "\n"))
                .font(.footnote.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle("用机诊断日志")
        .toolbar {
            if !entries.isEmpty {
                ShareLink(item: entries.joined(separator: "\n"))
                Button("清空", role: .destructive) {
                    LaundryDiagnostics.clear()
                    entries = []
                }
            }
        }
        .onAppear { entries = LaundryDiagnostics.entries }
    }
}
#endif

// MARK: - 我的洗衣房

/// 首页和手表共用已选门店的 ID，日常刷新不再查询附近门店。
enum LaundryIdleFetcher {
    static func load(selection saved: LaundryShopSelection) async throws -> LaundryShopInventory {
        let service = LaundryDeviceService()
        do {
            return try await service.fetchWasherStatus(shopID: saved.id, shopName: saved.name)
        } catch {
            try Task.checkCancellation()
            return try await service.fetchInventory(shopID: saved.id, shopName: saved.name)
        }
    }
}

private struct LaundryRoomContent: View {
    let selection: LaundryShopSelection
    let refresh: Int
    let preferences: LaundryPreferences

    var body: some View {
        ToolQuery(
            query: selection.id,
            load: { _ in try await LaundryIdleFetcher.load(selection: selection) },
            refreshID: refresh,
            content: { roomContent(inventory: $0, isLoading: false) },
            loadingContent: { roomContent(inventory: $0, isLoading: $1) }
        )
    }

    @ViewBuilder
    private func roomContent(inventory: LaundryShopInventory?, isLoading: Bool) -> some View {
        let machines = inventory.map { ($0.allDevices ?? $0.availableDevices).map { LaundryMachineRef(id: $0.id, name: $0.name) } }
        Section {
            LaundryRoomHero(name: selection.name, idleCount: inventory?.availableDevices.count,
                            totalCount: inventory?.allDevices?.count ?? selection.machineCount, isLoading: isLoading)
                .task(id: selection.id) { await preferences.backfillMachineCount(for: selection) }
                .task(id: machines) {
                    if let machines, preferences.shop?.id == selection.id {
                        preferences.remember(machines)
                    }
                }
        }
        if let inventory, let machines {
            let states = LaundryMachineState.states(for: inventory)
            LaundryFollowedSection(preferences: preferences, states: states)
            LaundryMachineSections(machines: machines, states: states, preferences: preferences)
        }
    }
}

private enum LaundryMachineState: Equatable {
    case idle, running(String?), stopped, unavailable

    static func states(for inventory: LaundryShopInventory) -> [String: Self] {
        var result: [String: Self] = [:]
        for device in inventory.allDevices ?? [] {
            switch device.workStatus {
            case 20: result[device.id] = .running(device.expectedEndTime)
            case 40: result[device.id] = .stopped
            default: break
            }
        }
        for device in inventory.availableDevices { result[device.id] = .idle }
        return result
    }

    var description: Text {
        switch self {
        case .idle: Text("空闲")
        case .running(let time?): Text("使用中，预计 \(time) 结束")
        case .running(nil): Text("使用中")
        case .stopped: Text("停用")
        case .unavailable: Text("暂不可用")
        }
    }
}

private struct LaundryRoomHero: View {
    let name: String
    let idleCount: Int?
    let totalCount: Int?
    let isLoading: Bool

    @ScaledMetric(relativeTo: .largeTitle) private var numberSize: CGFloat = 56

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(name)
                .font(.headline)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(idleCount.map(String.init) ?? "—")
                    .font(.system(size: numberSize, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle((idleCount ?? 0) > 0 ? Color.teal : Color.secondary)
                Text("台空闲")
                    .font(.title3.weight(.medium))
                Spacer(minLength: 8)
                if let totalCount, totalCount >= (idleCount ?? 0) {
                    Text("共 \(totalCount) 台")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            if isLoading {
                LaundryLoadingStrip()
            } else if let idleCount, let totalCount, totalCount > 0, idleCount <= totalCount {
                LaundryCapacityStrip(idle: idleCount, total: totalCount)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

private struct LaundryLoadingStrip: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let segmentWidth = width * 0.32
            let segment = Capsule()
                .fill(LinearGradient(colors: [.teal.opacity(0), .teal], startPoint: .leading, endPoint: .trailing))
                .frame(width: segmentWidth)

            Capsule()
                .fill(Color.secondary.opacity(0.24))
                .overlay(alignment: .leading) {
                    if reduceMotion {
                        segment.offset(x: (width - segmentWidth) / 2)
                    } else {
                        segment.phaseAnimator([false, true]) { segment, atEnd in
                            segment.offset(x: atEnd ? width : -segmentWidth)
                        } animation: { atEnd in
                            atEnd ? .linear(duration: 0.7) : nil
                        }
                    }
                }
                .clipShape(Capsule())
        }
        .frame(height: 4)
        .accessibilityLabel("正在获取洗衣机状态")
    }
}

/// 每台设备一格，空闲的部分着色；设备过多时退化成进度条
private struct LaundryCapacityStrip: View {
    let idle: Int
    let total: Int

    var body: some View {
        if total <= 40 {
            HStack(spacing: 2) {
                ForEach(0..<total, id: \.self) { index in
                    Capsule()
                        .fill(index < idle ? Color.teal : Color.secondary.opacity(0.18))
                        .frame(height: 10)
                }
            }
            .accessibilityHidden(true)
        } else {
            ProgressView(value: Double(idle), total: Double(total))
                .tint(.teal)
                .accessibilityHidden(true)
        }
    }
}

private struct LaundryFollowedSection: View {
    let preferences: LaundryPreferences
    let states: [String: LaundryMachineState]

    var body: some View {
        let followed = preferences.followedMachines
        let ordered = followed.filter { states[$0.id] == .idle } + followed.filter { states[$0.id] != .idle }
        Section {
            if ordered.isEmpty {
                Text("轻点设备即可关注。机号下方的时间为预计结束时间。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(ordered) { machine in
                    let state = states[machine.id] ?? .unavailable
                    let isIdle = state == .idle
                    HStack(spacing: 12) {
                        Circle()
                            .fill(isIdle ? Color.teal : Color.secondary.opacity(0.35))
                            .frame(width: 9, height: 9)
                        Text(machine.name)
                            .foregroundStyle(isIdle ? .primary : .secondary)
                        Spacer(minLength: 8)
                        state.description
                            .font(.subheadline.weight(isIdle ? .semibold : .regular))
                            .foregroundStyle(isIdle ? Color.teal : Color.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .swipeActions {
                        Button("取消关注", role: .destructive) { preferences.toggleFollow(machine) }
                    }
                }
            }
        } header: {
            HStack {
                Text("关注的洗衣机")
                Spacer()
                NavigationLink("管理") {
                    LaundryFollowManager(preferences: preferences, states: states)
                }
                .font(.subheadline)
            }
        }
    }
}

private struct LaundryMachineSections: View {
    #if os(macOS)
    @ScaledMetric(relativeTo: .title3) private var tileWidth: CGFloat = 40
    #else
    @ScaledMetric(relativeTo: .title3) private var tileWidth: CGFloat = 60
    #endif
    let machines: [LaundryMachineRef]
    let states: [String: LaundryMachineState]
    let preferences: LaundryPreferences

    var body: some View {
        let currentIDs = Set(machines.map(\.id))
        let unavailable = preferences.knownMachines.filter { !currentIDs.contains($0.id) }
        let groups = LaundryMachineGroup.make((machines + unavailable).sorted { LaundryMachineLabel.precedes($0, $1) })
        if groups.isEmpty {
            Section("空闲设备") {
                Text("暂时没有空闲设备，稍后下拉刷新看看。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        } else {
            #if os(macOS)
            VStack(alignment: .leading, spacing: 12) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 14, alignment: .top)], spacing: 14) {
                    ForEach(groups) { group in
                        VStack(spacing: 12) {
                            groupHeader(group).font(.headline)
                            tiles(group)
                        }
                        .academicCard(padding: 12, radius: 14)
                    }
                }
                Text("轻点设备即可关注或取消关注。").font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.vertical, 10)
            #else
            ForEach(groups) { group in
                Section {
                    tiles(group).padding(.vertical, 6)
                } header: {
                    groupHeader(group)
                } footer: {
                    if group.id == groups.last?.id {
                        Text("轻点设备即可关注或取消关注。")
                    }
                }
            }
            #endif
        }
    }

    private func groupHeader(_ group: LaundryMachineGroup) -> some View {
        HStack {
            Text(group.title)
            Spacer()
            Text("\(group.machines.count(where: { states[$0.id] == .idle })) 台空闲")
        }
    }

    private func tiles(_ group: LaundryMachineGroup) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: tileWidth), spacing: 8)], spacing: 8) {
            ForEach(group.machines) { machine in
                LaundryMachineTile(machine: machine, preferences: preferences, state: states[machine.id] ?? .unavailable)
            }
        }
    }
}

private struct LaundryMachineTile: View {
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.appPalette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    let machine: LaundryMachineRef
    let preferences: LaundryPreferences
    /// 不可用的设备用淡灰色表示，但仍然显示出来，可以提前关注。
    let state: LaundryMachineState
    private var isIdle: Bool { state == .idle }

    var body: some View {
        let accent = isIdle ? palette.accent(in: colorScheme, contrast: contrast) : Color.secondary
        let followed = preferences.isFollowing(machine.id)
        let label = LaundryMachineLabel(machine.name)
        let style: Font.TextStyle = label.number == nil ? .footnote : .title3
        Button {
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { preferences.toggleFollow(machine) }
        } label: {
            VStack(spacing: 2) {
                Text(label.shortTitle)
                    .font(.system(style, design: .rounded).weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    .minimumScaleFactor(typeSize.isAccessibilitySize ? 1 : 0.6)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(isIdle || contrast == .increased ? .primary : .secondary)
                if case .running(let time?) = state {
                    Text(verbatim: time)
                        .font(.caption.monospacedDigit().weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(.primary)
                } else if differentiate || state == .stopped || state == .running(nil) {
                    state.description
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(accent.opacity(isIdle ? (followed ? 0.22 : 0.1) : 0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(contrast == .increased ? Color.primary : accent.opacity(isIdle ? 1 : 0.55),
                                  lineWidth: followed ? 1.5 : (contrast == .increased ? 1 : 0))
            }
            .overlay(alignment: .topTrailing) {
                if followed {
                    Image(systemName: "star.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(contrast == .increased ? Color.primary : Color.orange.opacity(isIdle ? 1 : 0.5))
                        .padding(5)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        #if !os(visionOS)
        .sensoryFeedback(.selection, trigger: followed)
        #endif
        .accessibilityLabel(machine.name)
        .accessibilityInputLabels([Text(verbatim: machine.name), Text(verbatim: label.shortTitle),
                                   Text("\(label.shortTitle)号洗衣机")])
        .accessibilityValue(Text("\(state.description)，\(followed ? Text("已关注") : Text("未关注"))"))
        .accessibilityHint(followed ? Text("取消关注") : Text("关注设备"))
    }
}

private struct LaundryFollowManager: View {
    let preferences: LaundryPreferences
    let states: [String: LaundryMachineState]

    var body: some View {
        let groups = LaundryMachineGroup.make(preferences.knownMachines)
        FiveEggsGroupedPage {
            if groups.isEmpty {
                ContentUnavailableView(
                    "还没有记录到设备",
                    systemImage: "washer",
                    description: Text("查询到设备后，就可以在这里关注。")
                )
                .listRowBackground(Color.clear)
            } else {
                // 和主页的空闲网格同一种方块；不可用的设备淡灰显示，但不隐藏。
                ForEach(groups) { group in
                    Section {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 60), spacing: 8)], spacing: 8) {
                            ForEach(group.machines) { machine in
                                LaundryMachineTile(machine: machine, preferences: preferences, state: states[machine.id] ?? .unavailable)
                            }
                        }
                        .padding(.vertical, 6)
                    } header: {
                        Text(group.title)
                    }
                }
            }
        }
        .navigationTitle("管理关注")
        .fiveEggsInlineTitle()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("全部取消") { preferences.unfollowAll() }
                    .disabled(preferences.followedMachines.isEmpty)
            }
        }
    }
}

private struct LaundryChooseShopPrompt: View {
    let choose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: "washer")
                .font(.system(size: 34))
                .foregroundStyle(.teal)
            Text("选择常用洗衣房")
                .font(.title3.weight(.semibold))
            Text("允许定位后会推荐离你最近的一间。选好以后，打开这里就会直接显示它的空闲设备和你关注的洗衣机。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button(action: choose) {
                Text("选择洗衣房")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.top, 4)
        }
        .padding(.vertical, 8)
    }
}

// MARK: - 选择洗衣房

private struct LaundryShopPicker: View {
    let preferences: LaundryPreferences

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    /// nil 表示仍在定位
    @State private var location: LaundryLocationResult?
    #if os(macOS)
    @State private var useCampus = true
    #else
    @State private var useCampus = false
    #endif
    @State private var page = 1
    @State private var locateAttempt = 0

    private var searchCoordinate: LaundryCoordinate? { useCampus ? nil : location?.coordinate }

    var body: some View {
        NavigationStack {
            List {
                Section { locationStatus }
                if useCampus || location != nil {
                    LaundryShopResults(
                        search: LaundryShopSearch(coordinate: searchCoordinate, page: page),
                        isNearby: searchCoordinate != nil,
                        currentID: preferences.shop?.id,
                        page: $page
                    ) { shop in
                        preferences.select(LaundryShopSelection(id: shop.id, name: shop.name, coordinate: searchCoordinate,
                                                                page: page, machineCount: shop.machineCount))
                        dismiss()
                    }
                }
            }
            .fiveEggsGroupedList()
            .navigationTitle("选择洗衣房")
            .fiveEggsSheetTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .task(id: locateAttempt) {
                guard !useCampus else { return }
                location = nil
                let locator = LaundryLocator()
                let result = await locator.locate()
                page = 1
                location = result
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 560, minHeight: 400, idealHeight: 540)
        #endif
    }

    @ViewBuilder private var locationStatus: some View {
        if useCampus {
            statusRow("正在显示黄家湖校区附近", systemImage: "building.columns", actionTitle: "用我的位置") {
                useCampus = false
                page = 1
                if location?.coordinate == nil { locateAttempt += 1 }
            }
        } else {
            nearbyStatus
        }
    }

    @ViewBuilder private var nearbyStatus: some View {
        switch location {
        case nil:
            HStack(spacing: 10) {
                ProgressView()
                Text("正在定位，以便推荐最近的洗衣房")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        case .located?:
            statusRow("已按你的位置排序", systemImage: "location.fill", actionTitle: "改看黄家湖校区") {
                useCampus = true
                page = 1
            }
        case .denied?:
            statusRow("未允许定位，正在显示黄家湖校区附近", systemImage: "location.slash", actionTitle: "打开设置") {
                #if os(macOS)
                if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_LocationServices") { openURL(url) }
                #else
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                #endif
            }
        case .unavailable?:
            statusRow("暂时无法定位，正在显示黄家湖校区附近", systemImage: "location.slash", actionTitle: "重新定位") {
                locateAttempt += 1
            }
        }
    }

    private func statusRow(_ text: LocalizedStringKey, systemImage: String, actionTitle: LocalizedStringKey, perform: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(.teal)
                .frame(width: 20)
            Text(text)
                .font(.subheadline)
            Spacer(minLength: 8)
            Button(actionTitle, action: perform)
                .font(.subheadline.weight(.medium))
                .buttonStyle(.borderless)
        }
    }
}

private struct LaundryShopResults: View {
    let search: LaundryShopSearch
    let isNearby: Bool
    let currentID: String?
    @Binding var page: Int
    let choose: (LaundryShop) -> Void

    var body: some View {
        ToolQuery(query: search, load: { try await $0.load() }) { shops in
            // 附近门店接口按距离返回，第一页第一家即为推荐
            let featured = search.page == 1 ? shops.items.first : nil
            let others = featured == nil ? shops.items : Array(shops.items.dropFirst())
            if let featured {
                Section {
                    Button {
                        choose(featured)
                    } label: {
                        LaundryFeaturedShop(
                            name: featured.name, free: featured.freeMachine, total: featured.machineCount,
                            isNearby: isNearby, isCurrent: "\(featured.id)" == currentID
                        )
                    }
                }
            }
            if featured == nil || !others.isEmpty {
                Section {
                    ToolRows(items: others) { shop in
                        Button {
                            choose(shop)
                        } label: {
                            LaundryShopRow(name: shop.name, free: shop.freeMachine, total: shop.machineCount,
                                           isCurrent: "\(shop.id)" == currentID)
                        }
                    }
                } header: {
                    Text(featured == nil ? "附近的洗衣房" : "其他洗衣房")
                }
            }
            ToolPageLinks(previous: page > 1 ? { page -= 1 } : nil,
                          next: !shops.items.isEmpty && shops.total > 0 && page <= (shops.total - 1) / 10 ? { page += 1 } : nil)
        }
    }
}

private struct LaundryFeaturedShop: View {
    @Environment(\.appPalette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    let name: String
    let free: Int?
    let total: Int?
    let isNearby: Bool
    let isCurrent: Bool

    var body: some View {
        let accent = palette.accent(in: colorScheme)
        let freeText = free.map { String($0) } ?? "—"
        VStack(alignment: .leading, spacing: 12) {
            Label(isNearby ? "离你最近" : "黄家湖校区推荐", systemImage: isNearby ? "location.fill" : "building.columns")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.teal)
            Text(name)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.primary)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(freeText)
                    .font(.system(.largeTitle, design: .rounded).weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle((free ?? 0) > 0 ? Color.teal : Color.secondary)
                Text("台空闲")
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                if let total {
                    Text("共 \(total) 台")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Text(isCurrent ? "当前的洗衣房" : "设为我的洗衣房")
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .foregroundStyle(isCurrent ? accent : Color.white)
                .background(isCurrent ? accent.opacity(0.12) : palette.buttonFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .padding(.vertical, 6)
    }
}

private struct LaundryShopRow: View {
    let name: String
    let free: Int?
    let total: Int?
    let isCurrent: Bool

    var body: some View {
        let freeText = free.map { String($0) } ?? "—"
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(name)
                    .foregroundStyle(.primary)
                HStack(spacing: 10) {
                    Text("空闲 \(freeText) 台")
                        .foregroundStyle((free ?? 0) > 0 ? Color.teal : Color.secondary)
                    if let total {
                        Text("共 \(total) 台")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
            }
            Spacer(minLength: 8)
            if isCurrent {
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.teal)
            }
        }
        .padding(.vertical, 2)
    }
}

private struct LaundryMachineGroup: Identifiable {
    let id: String
    let title: String
    var machines: [LaundryMachineRef]

    /// 保持传入顺序分组（设备服务返回的空闲名单已按区、楼栋、机号排好）
    static func make(_ machines: [LaundryMachineRef]) -> [LaundryMachineGroup] {
        var groups: [LaundryMachineGroup] = []
        var indexByKey: [String: Int] = [:]
        for machine in machines {
            let label = LaundryMachineLabel(machine.name)
            if let index = indexByKey[label.groupKey] {
                groups[index].machines.append(machine)
            } else {
                indexByKey[label.groupKey] = groups.count
                groups.append(LaundryMachineGroup(id: label.groupKey, title: label.groupTitle, machines: [machine]))
            }
        }
        return groups
    }
}

// MARK: - 正在洗衣

private struct LaundryRunningCard: View {
    let snapshot: LaundryOrderSnapshot
    let session: LaundrySession
    let report: (String) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .largeTitle) private var countdownSize: CGFloat = 44

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(snapshot.order.machineName ?? String(localized: "洗衣机"))
                        .font(.headline)
                    if let shop = snapshot.order.shopName {
                        Text(shop)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                #if os(iOS)
                liveActivityButton
                #endif
            }
            countdown
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var countdown: some View {
        if let seconds = snapshot.remainingSeconds, seconds > 0 {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                if let remaining = snapshot.remainingSeconds(at: context.date), remaining > 0 {
                    let layout = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                        : AnyLayout(HStackLayout(alignment: .lastTextBaseline))
                    layout {
                        Text(Duration.seconds(remaining).formatted(.time(pattern: .minuteSecond)))
                            .font(.system(size: countdownSize, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                        if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
                        if let end = snapshot.estimatedCompletionTime {
                            Text("预计 \(end.formatted(date: .omitted, time: .shortened)) 完成")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Label("预计时间已到，等待订单确认", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                }
            }
        } else {
            Text("等待订单确认或暂无预计时间")
                .foregroundStyle(.secondary)
        }
    }

    #if os(iOS)
    @ViewBuilder private var liveActivityButton: some View {
        if session.trackedOrderIDs.contains(snapshot.order.id) {
            Button {
                Task { await session.stopActivity(snapshot.order.id) }
            } label: {
                LaundryChip(title: "停止实时活动", systemImage: "stop.fill", tint: .secondary)
            }
            .buttonStyle(.borderless)
        } else if (snapshot.remainingSeconds(at: .now) ?? 0) > 0 {
            Button {
                startActivity()
            } label: {
                LaundryChip(title: "实时活动", systemImage: "plus", tint: .teal)
            }
            .buttonStyle(.borderless)
        }
    }

    private func startActivity() {
        Task {
            do {
                guard LaundryLiveActivities.enabled else {
                    report(String(localized: "当前设备未开启实时活动"))
                    return
                }
                try await session.startActivity(snapshot)
            } catch {
                report(String(localized: "无法启动实时活动"))
            }
        }
    }
    #endif
}

private struct LaundryChip: View {
    let title: LocalizedStringKey
    let systemImage: String
    let tint: Color

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .foregroundStyle(tint)
            .background(tint.opacity(0.12), in: Capsule())
    }
}

// MARK: - 登录

private struct LaundrySignInSheet: View {
    let session: LaundrySession

    @Environment(\.dismiss) private var dismiss
    @State private var phone = ""
    @State private var code = ""
    @State private var smsSentAt: Date?
    @State private var busy = false
    @State private var showsWebLogin = false
    @State private var message: String?
    @FocusState private var codeFocused: Bool

    private var trimmedPhone: String { phone.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedCode: String { code.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        TextField("手机号", text: $phone)
                            #if !os(macOS)
                            .keyboardType(.phonePad)
                            #endif
                            .textContentType(.telephoneNumber)
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            let wait = resendWait(at: context.date)
                            let title: LocalizedStringKey = wait > 0 ? "\(wait) 秒后可重发" : (smsSentAt == nil ? "获取验证码" : "重新发送")
                            Button(title) { sendSMS() }
                                .disabled(busy || wait > 0 || trimmedPhone.isEmpty)
                        }
                        .font(.subheadline.weight(.medium))
                        .buttonStyle(.borderless)
                    }
                    TextField("短信验证码", text: $code)
                        #if !os(macOS)
                        .keyboardType(.numberPad)
                        #endif
                        .textContentType(.oneTimeCode)
                        .focused($codeFocused)
                } footer: {
                    Text("查询洗衣房和空闲设备不需要登录。")
                }

                Section {
                    Button {
                        signIn()
                    } label: {
                        HStack {
                            Spacer()
                            if busy { ProgressView() } else { Text("登录").fontWeight(.semibold) }
                            Spacer()
                        }
                    }
                    .disabled(busy || smsSentAt == nil || trimmedCode.isEmpty)
                }

                Section {
                    Button("改用物联网设备账户网页登录") { showsWebLogin = true }
                        .disabled(busy)
                } footer: {
                    Text("遇到人机验证时会自动打开网页登录。")
                }
            }
            .fiveEggsListBackground()
            .navigationTitle("登录物联网设备账户")
            .fiveEggsSheetTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onChange(of: phone) { smsSentAt = nil }
            .sheet(isPresented: $showsWebLogin) {
                LaundryWebSignIn { credential in
                    try session.signIn(credential)
                    showsWebLogin = false
                }
            }
            .alert("物联网设备", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("好", role: .cancel) { message = nil }
            } message: {
                Text(message ?? "")
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, idealWidth: 500, minHeight: 290, idealHeight: 360)
        #endif
    }

    private func resendWait(at date: Date) -> Int {
        guard let smsSentAt else { return 0 }
        return max(0, 60 - Int(date.timeIntervalSince(smsSentAt)))
    }

    private func sendSMS() {
        busy = true
        let number = trimmedPhone
        Task {
            defer { busy = false }
            do {
                try await LaundryAuthService().sendSMSCode(to: number)
                if number == trimmedPhone {
                    smsSentAt = .now
                    codeFocused = true
                }
            } catch LaundryAuthError.captchaRequired {
                showsWebLogin = true
            } catch LaundryAuthError.responseFailure(let reason) {
                message = campusErrorMessage(reason)
            } catch {
                message = String(localized: "验证码发送失败，请检查手机号或改用物联网设备账户网页登录")
            }
        }
    }

    private func signIn() {
        busy = true
        let number = trimmedPhone
        let sms = trimmedCode
        Task {
            defer { busy = false }
            do {
                let credential = try await LaundryAuthService().login(phone: number, smsCode: sms)
                try session.signIn(credential)
                code = ""
                smsSentAt = nil
            } catch LaundryAuthError.captchaRequired {
                showsWebLogin = true
            } catch LaundryAuthError.responseFailure(let reason) {
                message = campusErrorMessage(reason)
            } catch {
                message = String(localized: "登录失败，请检查验证码或改用物联网设备账户网页登录")
            }
        }
    }
}

private struct LaundryWebSignIn: View {
    let onSignIn: (LaundryCredential) throws -> Void
    @Environment(\.dismiss) private var dismiss
    /// The sheet is the owner: creating its browser is deferred until the sheet actually
    /// appears. Constructing this View (for example during a transition) creates no WebKit objects.
    @State private var browser = WebKitBrowserOwner()
    @State private var busy = false
    @State private var error = false

    var body: some View {
        NavigationStack {
            ToolLoginBrowser(webView: browser.webView, url: LaundryWebLogin.url, loadState: browser.loadState)
                .id(browser.preparation)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    VStack(spacing: 8) {
                        if error {
                            Text("还没有读到登录状态，请先在网页中完成登录")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        Button {
                            confirm()
                        } label: {
                            Group {
                                if busy { ProgressView() } else { Text("已在网页登录，继续") }
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(busy)
                    }
                    .padding()
                    .background(.bar)
                }
                .navigationTitle("物联网设备账户网页登录")
                .fiveEggsSheetTitle()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { dismiss() }
                    }
                }
        }
        #if os(macOS)
        .frame(minWidth: 530, idealWidth: 640, minHeight: 440, idealHeight: 620)
        #endif
        .task(id: browser.preparation) {
            guard browser.webView == nil else { return }
            // `onAppear` is not used: SwiftUI may run it during sheet presentation before
            // the representable is mounted. This main-actor task materialises the browser once.
            browser.prepare { WebKitLifecycle.makeNonPersistentWebView() }
        }
    }

    private func confirm() {
        guard !busy else { return }
        guard let webView = browser.webView else {
            // The browser has not appeared yet (or the sheet is already tearing down).
            error = true
            return
        }
        busy = true
        Task {
            defer { busy = false }
            do { try onSignIn(await LaundryWebLogin.credential(from: webView)) }
            catch { self.error = true }
        }
    }
}

/// A caller-owned WKWebView. A nil owner renders a plain platform placeholder and performs
/// no WebKit work; `make` loads the supplied URL only once per owner/load-state pair.
struct ToolLoginBrowser: FiveEggsPlatformBrowser {
    let webView: WKWebView?
    let url: URL
    let loadState: WebKitLoadState

    init(webView: WKWebView?, url: URL, loadState: WebKitLoadState? = nil) {
        self.webView = webView
        self.url = url
        self.loadState = loadState ?? MainActor.assumeIsolated { WebKitLoadState() }
    }

    #if os(macOS)
    func makeNSView(context: Context) -> NSView {
        if let webView {
            // The owner creates this view once. A remount reuses the owner's load state
            // instead of restarting an in-flight login.
            WebKitLifecycle.load(url, in: webView, state: loadState)
            return webView
        }
        return WebKitLifecycle.makePlaceholderView()
    }

    func updateNSView(_ view: NSView, context: Context) {}
    #else
    func makeUIView(context: Context) -> UIView {
        if let webView {
            WebKitLifecycle.load(url, in: webView, state: loadState)
            return webView
        }
        return WebKitLifecycle.makePlaceholderView()
    }

    func updateUIView(_ view: UIView, context: Context) {}
    #endif
}

// MARK: - 历史订单

struct LaundryOrders: View {
    let session: LaundrySession
    @State private var page = 1

    var body: some View {
        FiveEggsGroupedPage {
            ToolQuery(query: page, load: { page in try await session.authorized { account in
                try await LaundryOrderService().fetchOrders(credential: account, page: page)
            } }) { orders in
                ToolRows(items: orders.items) { order in
                    NavigationLink {
                        FiveEggsGroupedPage {
                            ToolQuery(query: order.id, load: { id in try await session.authorized {
                                try await LaundryOrderService().fetchOrderDetail(orderID: id, credential: $0)
                            } }) { snapshot in
                                LaundryOrderInfo(order: snapshot.order, listCreatedAt: order.createdAt, listPrice: order.payPrice,
                                                 estimatedCompletionTime: snapshot.estimatedCompletionTime)
                                if snapshot.order.orderType == 1,
                                   snapshot.order.parentTypeId == "c9892cb4-bd78-40f6-83c2-ba73383b090a",
                                   ShowerSettlementView.isPayable(status: snapshot.order.orderStatus, isWasherOrder: true) {
                                    ShowerSettlementView(session: session, orderID: snapshot.order.id,
                                                         initialStatus: snapshot.order.orderStatus, title: "洗衣付款",
                                                         isWasherOrder: true)
                                } else if snapshot.order.orderType == 3 {
                                    let labels = [snapshot.order.machineName, snapshot.order.machineFunctionName].compactMap { $0 }
                                    if labels.contains(where: { $0.contains("饮水") }) {
                                        ShowerSettlementView(session: session, orderID: snapshot.order.id,
                                                             initialStatus: snapshot.order.orderStatus, title: "直饮水结算")
                                    } else if labels.contains(where: { $0.contains("淋浴") || $0.contains("热水") || $0.contains("沐浴") }) {
                                        ShowerSettlementView(session: session, orderID: snapshot.order.id,
                                                             initialStatus: snapshot.order.orderStatus)
                                    }
                                }
                            }
                        }
                        .navigationTitle("订单详情")
                        .fiveEggsInlineTitle()
                    } label: {
                        LaundryOrderRow(order: order)
                    }
                }
                ToolPageLinks(previous: page > 1 ? { page -= 1 } : nil,
                              next: orders.nextPage.map { next in { page = next } })
            }
        }
        .navigationTitle("历史订单")
    }
}

private func laundryCreationTime(_ date: Date, time: Date.FormatStyle.TimeStyle) -> String {
    date.formatted(Date.FormatStyle(
        date: .abbreviated, time: time, timeZone: TimeZone(identifier: "Asia/Shanghai")!
    ))
}

private extension LaundryOrder {
    var displayTitle: String {
        machineName ?? machineFunctionName ?? String(localized: "设备订单")
    }
}

private struct LaundryOrderRow: View {
    let order: LaundryOrder

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(order.displayTitle)
                .font(.body.weight(.medium))
            LaundryMetaRow(items: [order.machineName == nil ? nil : order.machineFunctionName, order.shopName].compactMap { $0 })
            if let createdAt = order.createdAt {
                Text(laundryCreationTime(createdAt, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

private struct LaundryOrderInfo: View {
    let order: LaundryOrder
    let listCreatedAt: Date?
    let listPrice: Decimal?
    let estimatedCompletionTime: Date?

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text(order.displayTitle)
                    .font(.title3.weight(.semibold))
                if let shop = order.shopName {
                    Text(shop)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
        Section {
            LabeledContent("功能", value: order.machineFunctionName ?? "—")
            if let price = order.payPrice ?? listPrice {
                LabeledContent("订单金额", value: price.formatted(.currency(code: "CNY").precision(.fractionLength(2))))
            }
            if let createdAt = order.createdAt ?? listCreatedAt {
                LabeledContent("下单时间", value: laundryCreationTime(createdAt, time: .standard))
            }
            if let time = estimatedCompletionTime {
                LabeledContent("预计完成", value: time.formatted(date: .abbreviated, time: .shortened))
            }
        }
        .modifier(AccessibleDetailLayout())
    }
}

private struct LaundryMetaRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let items: [String]

    var body: some View {
        if !items.isEmpty {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(spacing: 10))
            layout {
                ForEach(items.indices, id: \.self) { Text(items[$0]) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
        }
    }
}

#if DEBUG
private enum LaundryOrderSamples {
    static let orders: [LaundryOrder] = [
        sample("wash", "洗衣机 08", "标准洗", "学生公寓洗衣房", "2026-11-30 21:39:25"),
        sample("shower", "热水淋浴 06", "淋浴", "学生公寓浴室", "2026-11-29 19:08:03"),
        sample("water", "直饮水机 03", "饮水", "教学楼", "2026-11-28 08:05:42"),
        sample("unknown", "洗衣机 02", "快速洗", "学生公寓洗衣房", nil)
    ]

    static func sample(_ id: String, _ name: String.LocalizationValue, _ mode: String.LocalizationValue,
                       _ shop: String.LocalizationValue, _ time: String?) -> LaundryOrder {
        var fields: [String: Any] = [
            "id": id, "orderType": id == "water" || id == "shower" ? 3 : 1, "orderStatus": 3,
            "machineName": String(localized: name), "machineFunctionName": String(localized: mode),
            "shopName": String(localized: shop)
        ]
        fields["createTime"] = time
        if id == "wash" { fields["payPrice"] = "3.00" }
        return try! JSONDecoder().decode(LaundryOrder.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    static func detail(_ order: LaundryOrder) -> some View {
        // 淋浴样例模拟详情缺少时间，使用列表时间。
        let detail = order.id == "shower" ? sample("shower", "热水淋浴 06", "淋浴", "学生公寓浴室", nil) : order
        return List {
            LaundryOrderInfo(order: detail, listCreatedAt: order.createdAt, listPrice: order.payPrice,
                             estimatedCompletionTime: order.id == "wash" ? order.createdAt?.addingTimeInterval(1800) : nil)
        }
        .navigationTitle("订单详情")
        .fiveEggsInlineTitle()
    }

    static var history: some View {
        NavigationStack {
            List(orders) { order in
                NavigationLink { detail(order) } label: { LaundryOrderRow(order: order) }
            }
            .fiveEggsGroupedList()
            .navigationTitle("历史订单")
        }
    }
}

#Preview("历史订单") {
    LaundryOrderSamples.history
}

#Preview("订单详情") {
    NavigationStack { LaundryOrderSamples.detail(LaundryOrderSamples.orders[0]) }
}

#Preview("物联网设备") {
    NavigationStack {
        LaundryTool(session: LaundrySession(), previewDevice: .example)
    }
}
#endif
