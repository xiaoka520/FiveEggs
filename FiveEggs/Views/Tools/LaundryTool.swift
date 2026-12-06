
import CoreLocation
import SwiftUI
import WebKit
import WUSTFoundation

extension LaundryOrderSnapshot {
    var estimatedEnd: Date? {
        remainingSeconds.map { observedAt.addingTimeInterval(Double($0)) }
    }
}

@Observable
final class LaundrySession {
    private(set) var credential: LaundryCredential?
    private(set) var running: [LaundryOrderSnapshot]?
    private(set) var orderError = false
    private(set) var trackedOrderIDs: Set<String> = []
    enum WasherCheckout {
        case awaitingOrder
        case created(String)
    }

    private var washerCheckouts: [String: [String: WasherCheckout]] = [:]
    private var checkingOrders = false
    private var monitors: [String: LaundryOrderMonitor] = [:]
    private let legacyCacheKey = "encryptedLaundryCredential"
    private let stateKey = "laundryCredentialState.v1"
    private let accountBinding = Data("fiveeggs.laundry.credential".utf8)
    private let onCredentialChange: () -> Void
    private(set) var credentialModifiedAt = Date.distantPast

    private struct StoredCredential: Codable {
        let ciphertext: Data?
        let modifiedAt: Date
    }

    init(onCredentialChange: @escaping () -> Void = {}) {
        self.onCredentialChange = onCredentialChange
    }

    func restore() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: stateKey) {
            guard let stored = try? JSONDecoder().decode(StoredCredential.self, from: data) else { return }
            if let ciphertext = stored.ciphertext {
                guard let account = openCredential(ciphertext) else { return }
                credential = account
            } else {
                credential = nil
            }
            credentialModifiedAt = stored.modifiedAt
        } else if let encrypted = defaults.data(forKey: legacyCacheKey), let account = openCredential(encrypted) {
            credential = account
            credentialModifiedAt = account.lastVerifiedAt
        }
        #if os(iOS)
        if credential != nil { trackedOrderIDs = LaundryLiveActivities.trackedOrderIDs }
        #endif
    }

    private func openCredential(_ data: Data) -> LaundryCredential? {
        guard let bytes = try? AccountDataVault.open(data, authenticating: accountBinding) else { return nil }
        return try? JSONDecoder().decode(LaundryCredential.self, from: bytes)
    }

    private func storeCredential(_ credential: LaundryCredential?, modifiedAt: Date) throws {
        let ciphertext = try credential.map {
            try AccountDataVault.seal(JSONEncoder().encode($0), authenticating: accountBinding)
        }
        let stored = StoredCredential(ciphertext: ciphertext, modifiedAt: modifiedAt)
        let defaults = UserDefaults.standard
        defaults.set(try JSONEncoder().encode(stored), forKey: stateKey)
        defaults.removeObject(forKey: legacyCacheKey)
        monitors.removeAll()
        running = nil
        orderError = false
        self.credential = credential
        credentialModifiedAt = modifiedAt
    }

    func signIn(_ credential: LaundryCredential) throws {
        let date = max(.now, credential.lastVerifiedAt, credentialModifiedAt.addingTimeInterval(0.001))
        try storeCredential(credential, modifiedAt: date)
        onCredentialChange()
    }

    func signOut(expired: Bool = false) async {
        let date = expired ? credentialModifiedAt : max(.now, credentialModifiedAt.addingTimeInterval(0.001))
        do { try storeCredential(nil, modifiedAt: date) }
        catch { return }
        onCredentialChange()
        await stopCredentialActivities()
    }

    func applyCloudCredential(_ incoming: LaundryCredential?, modifiedAt: Date) async throws {
        guard modifiedAt > credentialModifiedAt ||
            (modifiedAt == credentialModifiedAt && credential != nil &&
                (incoming == nil || incoming?.userID != credential?.userID ||
                    incoming?.lastVerifiedAt != credential?.lastVerifiedAt)) else { return }
        try storeCredential(incoming, modifiedAt: modifiedAt)
        if incoming == nil { await stopCredentialActivities() }
    }

    private func stopCredentialActivities() async {
        #if os(iOS)
        await LaundryLiveActivities.stop()
        trackedOrderIDs = LaundryLiveActivities.trackedOrderIDs
        #endif
    }

    func refreshRunning() async {
        guard let credential, !checkingOrders else { return }
        let credentialVersion = credentialModifiedAt
        checkingOrders = true
        defer { checkingOrders = false }
        do {
            let snapshots = try await LaundryOrderService().fetchRunningWashers(credential: credential)
            guard !Task.isCancelled, credentialModifiedAt == credentialVersion,
                  self.credential?.userID == credential.userID else { return }
            running = snapshots
            orderError = false
            #if os(iOS)
            await LaundryLiveActivities.reconcile(snapshots)
            if LaundryLiveActivities.autoStart {
                for snapshot in snapshots where snapshot.order.isRunningWasher {
                    try? await LaundryLiveActivities.start(snapshot)
                }
                await LaundryLiveActivities.reconcile(snapshots)
            }
            trackedOrderIDs = LaundryLiveActivities.trackedOrderIDs
            #endif
        } catch LaundryAuthError.loginRequired {
            guard !Task.isCancelled, credentialModifiedAt == credentialVersion,
                  self.credential?.userID == credential.userID else { return }
            await signOut(expired: true)
        } catch {
            if !Task.isCancelled, credentialModifiedAt == credentialVersion {
                orderError = true
            }
        }
    }

    #if os(iOS)
    var watchActivities: [WatchSnapshot.Washer]? {
        LaundryLiveActivities.watchTimers(for: trackedOrderIDs)
    }

    func startActivity(_ snapshot: LaundryOrderSnapshot) async throws {
        guard let credential else { return }
        try await LaundryLiveActivities.start(snapshot)
        monitors[snapshot.order.id] = LaundryOrderMonitor(orderID: snapshot.order.id, credential: credential, initialSnapshot: snapshot)
        trackedOrderIDs = LaundryLiveActivities.trackedOrderIDs
    }

    func stopActivity(_ id: String) async {
        await LaundryLiveActivities.stop(id)
        monitors.removeValue(forKey: id)
        trackedOrderIDs = LaundryLiveActivities.trackedOrderIDs
    }

    func maintainActivities() async {
        while !Task.isCancelled, credential != nil, !trackedOrderIDs.isEmpty {
            await refreshTrackedOrders()
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
        }
    }

    private func refreshTrackedOrders() async {
        guard let credential, !checkingOrders else { return }
        checkingOrders = true
        defer { checkingOrders = false }
        for id in trackedOrderIDs {
            guard !Task.isCancelled, self.credential?.firstVerifiedAt == credential.firstVerifiedAt else { return }
            let monitor = monitors[id] ?? LaundryOrderMonitor(orderID: id, credential: credential)
            monitors[id] = monitor
            do {
                let snapshot = try await authorized { _ in try await monitor.currentSnapshot() }
                guard !Task.isCancelled, self.credential?.firstVerifiedAt == credential.firstVerifiedAt,
                      trackedOrderIDs.contains(id) else { continue }
                if let index = running?.firstIndex(where: { $0.order.id == id }) {
                    if snapshot.order.isRunningWasher { running?[index] = snapshot }
                    else { running?.remove(at: index) }
                }
                await LaundryLiveActivities.reconcile(snapshot.order.isRunningWasher ? [snapshot] : [], only: id)
            } catch {
                continue
            }
        }
        trackedOrderIDs = LaundryLiveActivities.trackedOrderIDs
    }
    #endif
}

// MARK: - 主页

struct LaundryTool: View {
    let session: LaundrySession
    var previewDevice: LaundryScanDevice? = nil

    @State private var showsPicker = false
    @State private var showsSignIn = false
    @State private var refreshCount = 0
    @State private var message: String?

    private var preferences: LaundryPreferences { .shared }

    var body: some View {
        List {
            scanSection
            if previewDevice != nil {
                Section("我的洗衣房") {
                    Label("黄家湖 · 学生公寓洗衣房", systemImage: "building.2")
                    Text("空闲 4 台 · 共 8 台").foregroundStyle(.secondary)
                }
            } else {
                liveSections
            }
        }
        .fiveEggsGroupedList()
        .navigationTitle("饮水洗衣")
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
            if previewDevice == nil && preferences.shop == nil && !preferences.hasPromptedForShop {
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
        .sheet(isPresented: $showsSignIn) {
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
                    Label("历史订单", systemImage: "clock.arrow.circlepath")
                }
                Button("退出物联网设备账户", role: .destructive) {
                    Task { await session.signOut() }
                }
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

// MARK: - 我的洗衣房

private struct LaundryInventoryQuery: Hashable {
    let selection: LaundryShopSelection
    let refresh: Int
}

private enum LaundryShopLookupError: LocalizedError {
    case notFound

    var errorDescription: String? { "没有找到之前选择的洗衣房，请点右上角重新选择" }
}

/// 按保存的洗衣房重新找到门店并拉取空闲设备。不需要登录物联网设备账户。
enum LaundryIdleFetcher {
    static func load(selection saved: LaundryShopSelection) async throws -> LaundryShopInventory {
        // 门店对象只能从附近门店接口取得：用保存时的坐标和页码重新找到同一家店
        let service = LaundryDeviceService()
        for page in saved.lookupPages {
            if let coordinate = saved.coordinate {
                let shops = try await service.fetchNearbyShops(latitude: coordinate.latitude, longitude: coordinate.longitude, page: page)
                if let shop = shops.items.first(where: { "\($0.id)" == saved.id }) {
                    return try await service.fetchInventory(for: shop)
                }
            } else {
                let shops = try await service.fetchNearbyShops(page: page)
                if let shop = shops.items.first(where: { "\($0.id)" == saved.id }) {
                    return try await service.fetchInventory(for: shop)
                }
            }
        }
        throw LaundryShopLookupError.notFound
    }
}

private struct LaundryRoomContent: View {
    let selection: LaundryShopSelection
    let refresh: Int
    let preferences: LaundryPreferences

    var body: some View {
        ToolQuery(query: LaundryInventoryQuery(selection: selection, refresh: refresh), load: { query in
            try await LaundryIdleFetcher.load(selection: query.selection)
        }) { inventory in
            let idle = inventory.availableDevices.map { LaundryMachineRef(id: "\($0.id)", name: $0.name) }
            let shopName = inventory.shop.name
            Section {
                LaundryRoomHero(name: shopName, idleCount: idle.count, totalCount: inventory.shop.machineCount)
                    .task(id: idle) { preferences.remember(idle, shopName: shopName) }
            }
            LaundryFollowedSection(preferences: preferences, idleIDs: Set(idle.map(\.id)))
            LaundryIdleSections(machines: idle, preferences: preferences)
        }
    }
}

private struct LaundryRoomHero: View {
    let name: String
    let idleCount: Int
    let totalCount: Int?

    @ScaledMetric(relativeTo: .largeTitle) private var numberSize: CGFloat = 56

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(name)
                .font(.headline)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(String(idleCount))
                    .font(.system(size: numberSize, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(idleCount > 0 ? Color.teal : Color.secondary)
                Text("台空闲")
                    .font(.title3.weight(.medium))
                Spacer(minLength: 8)
                if let totalCount {
                    Text("共 \(totalCount) 台")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            if let totalCount, totalCount > 0 {
                LaundryCapacityStrip(idle: min(idleCount, totalCount), total: totalCount)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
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
    let idleIDs: Set<String>

    var body: some View {
        let followed = preferences.followedMachines
        let ordered = followed.filter { idleIDs.contains($0.id) } + followed.filter { !idleIDs.contains($0.id) }
        Section {
            if ordered.isEmpty {
                Text("轻点下方的空闲设备即可关注，关注的洗衣机会一直显示在这里。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(ordered) { machine in
                    let isIdle = idleIDs.contains(machine.id)
                    HStack(spacing: 12) {
                        Circle()
                            .fill(isIdle ? Color.teal : Color.secondary.opacity(0.35))
                            .frame(width: 9, height: 9)
                        Text(machine.name)
                        Spacer(minLength: 8)
                        Text(isIdle ? "空闲" : "暂不可用")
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
                    LaundryFollowManager(preferences: preferences, idleIDs: idleIDs)
                }
                .font(.subheadline)
            }
        }
    }
}

private struct LaundryIdleSections: View {
    let machines: [LaundryMachineRef]
    let preferences: LaundryPreferences

    var body: some View {
        let groups = LaundryMachineGroup.make(machines)
        if groups.isEmpty {
            Section("空闲设备") {
                Text("暂时没有空闲设备，稍后下拉刷新看看。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        } else {
            ForEach(groups) { group in
                Section {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 60), spacing: 8)], spacing: 8) {
                        ForEach(group.machines) { machine in
                            LaundryMachineTile(machine: machine, preferences: preferences)
                        }
                    }
                    .padding(.vertical, 6)
                } header: {
                    HStack {
                        Text(group.title)
                        Spacer()
                        Text("\(group.machines.count) 台空闲")
                    }
                } footer: {
                    if group.id == groups.last?.id {
                        Text("轻点设备即可关注或取消关注。")
                    }
                }
            }
        }
    }
}

private struct LaundryMachineTile: View {
    @Environment(\.appPalette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    let machine: LaundryMachineRef
    let preferences: LaundryPreferences
    /// 不可用的设备用淡灰色表示，但仍然显示出来，可以提前关注。
    var isIdle = true

    var body: some View {
        let accent = isIdle ? palette.accent(in: colorScheme) : Color.secondary
        let followed = preferences.isFollowing(machine.id)
        let label = LaundryMachineLabel(machine.name)
        let style: Font.TextStyle = label.number == nil ? .footnote : .title3
        Button {
            withAnimation(.snappy(duration: 0.2)) { preferences.toggleFollow(machine) }
        } label: {
            Text(label.shortTitle)
                .font(.system(style, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .lineLimit(2)
                .minimumScaleFactor(0.6)
                .multilineTextAlignment(.center)
                .foregroundStyle(isIdle ? .primary : .secondary)
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(accent.opacity(followed ? 0.22 : (isIdle ? 0.1 : 0.08)), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(accent, lineWidth: followed ? 1.5 : 0)
                }
                .overlay(alignment: .topTrailing) {
                    if followed {
                        Image(systemName: "star.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.orange)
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
        .accessibilityValue((followed ? "已关注" : "未关注") + (isIdle ? "" : "，暂不可用"))
        .accessibilityHint("轻点以关注或取消关注")
    }
}

private struct LaundryFollowManager: View {
    let preferences: LaundryPreferences
    let idleIDs: Set<String>

    var body: some View {
        let groups = LaundryMachineGroup.make(preferences.knownMachines)
        List {
            if groups.isEmpty {
                ContentUnavailableView(
                    "还没有记录到设备",
                    systemImage: "washer",
                    description: Text("设备出现在空闲名单后会记录在这里，之后可以随时关注。")
                )
                .listRowBackground(Color.clear)
            } else {
                // 和主页的空闲网格同一种方块；不可用的设备淡灰显示，但不隐藏。
                ForEach(groups) { group in
                    Section {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 60), spacing: 8)], spacing: 8) {
                            ForEach(group.machines) { machine in
                                LaundryMachineTile(machine: machine, preferences: preferences, isIdle: idleIDs.contains(machine.id))
                            }
                        }
                        .padding(.vertical, 6)
                    } header: {
                        Text(group.title)
                    }
                }
            }
        }
        .fiveEggsGroupedList()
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

private struct LaundryShopSearch: Hashable {
    let coordinate: LaundryCoordinate?
    let page: Int
}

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
                    ) { id, name in
                        preferences.select(LaundryShopSelection(id: id, name: name, coordinate: searchCoordinate, page: page))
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
    let choose: (String, String) -> Void

    var body: some View {
        ToolQuery(query: search, load: { search in
            let service = LaundryDeviceService()
            if let coordinate = search.coordinate {
                return try await service.fetchNearbyShops(latitude: coordinate.latitude, longitude: coordinate.longitude, page: search.page)
            }
            return try await service.fetchNearbyShops(page: search.page)
        }) { shops in
            // 附近门店接口按距离返回，第一页第一家即为推荐
            let featured = search.page == 1 ? shops.items.first : nil
            let others = featured == nil ? shops.items : Array(shops.items.dropFirst())
            if let featured {
                Section {
                    Button {
                        choose("\(featured.id)", featured.name)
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
                            choose("\(shop.id)", shop.name)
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

// MARK: - 定位

struct LaundryCoordinate: Codable, Hashable {
    var latitude: Double
    var longitude: Double
}

extension LaundryCoordinate {
    /// CoreLocation 给出的是 WGS-84，设备服务的附近门店接口要求高德（GCJ-02）坐标
    static func gcj02(fromWGS84 coordinate: CLLocationCoordinate2D) -> LaundryCoordinate {
        let lat = coordinate.latitude
        let lon = coordinate.longitude
        guard lon > 72.004, lon < 137.8347, lat > 0.8293, lat < 55.8271 else {
            return LaundryCoordinate(latitude: lat, longitude: lon)
        }
        let a = 6_378_245.0
        let ee = 0.006_693_421_622_965_943_23
        let pi = Double.pi
        let radLat = lat / 180.0 * pi
        let sinLat = sin(radLat)
        let magic = 1 - ee * sinLat * sinLat
        let sqrtMagic = sqrt(magic)
        let dLat = transformLatitude(lon - 105.0, lat - 35.0) * 180.0 / ((a * (1 - ee)) / (magic * sqrtMagic) * pi)
        let dLon = transformLongitude(lon - 105.0, lat - 35.0) * 180.0 / (a / sqrtMagic * cos(radLat) * pi)
        return LaundryCoordinate(latitude: lat + dLat, longitude: lon + dLon)
    }

    private static func transformLatitude(_ x: Double, _ y: Double) -> Double {
        let pi = Double.pi
        var result: Double = -100.0 + 2.0 * x + 3.0 * y
        result += 0.2 * y * y + 0.1 * x * y + 0.2 * sqrt(abs(x))
        result += (20.0 * sin(6.0 * x * pi) + 20.0 * sin(2.0 * x * pi)) * 2.0 / 3.0
        result += (20.0 * sin(y * pi) + 40.0 * sin(y / 3.0 * pi)) * 2.0 / 3.0
        result += (160.0 * sin(y / 12.0 * pi) + 320.0 * sin(y * pi / 30.0)) * 2.0 / 3.0
        return result
    }

    private static func transformLongitude(_ x: Double, _ y: Double) -> Double {
        let pi = Double.pi
        var result: Double = 300.0 + x + 2.0 * y
        result += 0.1 * x * x + 0.1 * x * y + 0.1 * sqrt(abs(x))
        result += (20.0 * sin(6.0 * x * pi) + 20.0 * sin(2.0 * x * pi)) * 2.0 / 3.0
        result += (20.0 * sin(x * pi) + 40.0 * sin(x / 3.0 * pi)) * 2.0 / 3.0
        result += (150.0 * sin(x / 12.0 * pi) + 300.0 * sin(x / 30.0 * pi)) * 2.0 / 3.0
        return result
    }
}

private enum LaundryLocationResult: Equatable {
    case located(LaundryCoordinate)
    case denied
    case unavailable

    var coordinate: LaundryCoordinate? {
        if case .located(let coordinate) = self { return coordinate }
        return nil
    }
}

/// 一次性定位：必要时请求“使用 App 期间”权限，10 秒内拿不到位置就放弃
@MainActor
private final class LaundryLocator: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var authorizationWaiters: [CheckedContinuation<Void, Never>] = []
    private var locationWaiter: CheckedContinuation<CLLocation?, Never>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func locate(timeout: Duration = .seconds(10)) async -> LaundryLocationResult {
        // 缺少 Info.plist 说明时系统不会弹窗，直接按无法定位处理，避免一直等待
        guard Bundle.main.object(forInfoDictionaryKey: "NSLocationWhenInUseUsageDescription") != nil else {
            return .unavailable
        }
        if manager.authorizationStatus == .notDetermined {
            await withCheckedContinuation { continuation in
                authorizationWaiters.append(continuation)
                manager.requestWhenInUseAuthorization()
            }
        }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            break
        case .denied, .restricted:
            return .denied
        default:
            return .unavailable
        }
        if let cached = manager.location, cached.timestamp.timeIntervalSinceNow > -300,
           cached.horizontalAccuracy >= 0, cached.horizontalAccuracy < 1_000 {
            return .located(.gcj02(fromWGS84: cached.coordinate))
        }
        guard let location = await requestLocation(timeout: timeout) else { return .unavailable }
        return .located(.gcj02(fromWGS84: location.coordinate))
    }

    private func requestLocation(timeout: Duration) async -> CLLocation? {
        finishLocation(nil)
        let timer = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            self?.finishLocation(nil)
        }
        defer { timer.cancel() }
        return await withCheckedContinuation { continuation in
            locationWaiter = continuation
            manager.requestLocation()
        }
    }

    private func finishLocation(_ location: CLLocation?) {
        locationWaiter?.resume(returning: location)
        locationWaiter = nil
    }

    private func resumeAuthorizationWaiters() {
        guard manager.authorizationStatus != .notDetermined else { return }
        let waiters = authorizationWaiters
        authorizationWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in self.resumeAuthorizationWaiters() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let location = locations.last
        Task { @MainActor in self.finishLocation(location) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.finishLocation(nil) }
    }
}

// MARK: - 偏好：常用洗衣房与关注的洗衣机

struct LaundryShopSelection: Codable, Hashable {
    var id: String
    var name: String
    /// 选择时使用的高德坐标；nil 表示黄家湖校区默认位置
    var coordinate: LaundryCoordinate?
    /// 选择时所在的页码，恢复时优先查这一页
    var page: Int

    var lookupPages: [Int] { [page] + (1...5).filter { $0 != page } }
}

struct LaundryMachineRef: Codable, Hashable, Identifiable {
    var id: String
    var name: String
}

@Observable
final class LaundryPreferences {
    static let shared = LaundryPreferences()

    private(set) var shop: LaundryShopSelection?
    private(set) var hasPromptedForShop: Bool
    /// 门店 ID → 关注的设备 ID
    private var followedIDs: [String: Set<String>]
    /// 门店 ID → 见过的设备（空闲名单只含空闲设备，所以逐次累积）
    private var catalogs: [String: [LaundryMachineRef]]

    @ObservationIgnored private let defaults: UserDefaults
    private static let storageKey = "laundryPreferences.v1"

    private struct Stored: Codable {
        var shop: LaundryShopSelection?
        var hasPromptedForShop: Bool
        var followedIDs: [String: Set<String>]
        var catalogs: [String: [LaundryMachineRef]]
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.data(forKey: Self.storageKey).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) }
        shop = stored?.shop
        hasPromptedForShop = stored?.hasPromptedForShop ?? false
        followedIDs = stored?.followedIDs ?? [:]
        catalogs = stored?.catalogs ?? [:]
    }

    var knownMachines: [LaundryMachineRef] {
        guard let shop else { return [] }
        return catalogs[shop.id] ?? []
    }

    var followedMachines: [LaundryMachineRef] {
        guard let shop else { return [] }
        let ids = followedIDs[shop.id] ?? []
        return (catalogs[shop.id] ?? []).filter { ids.contains($0.id) }
    }

    func isFollowing(_ machineID: String) -> Bool {
        guard let shop else { return false }
        return followedIDs[shop.id]?.contains(machineID) ?? false
    }

    func select(_ selection: LaundryShopSelection) {
        shop = selection
        hasPromptedForShop = true
        save()
    }

    func markPrompted() {
        guard !hasPromptedForShop else { return }
        hasPromptedForShop = true
        save()
    }

    func toggleFollow(_ machine: LaundryMachineRef) {
        guard let shopID = shop?.id else { return }
        _ = merge([machine], into: shopID)
        var ids = followedIDs[shopID] ?? []
        if ids.contains(machine.id) { ids.remove(machine.id) } else { ids.insert(machine.id) }
        followedIDs[shopID] = ids
        save()
    }

    func unfollowAll() {
        guard let shopID = shop?.id else { return }
        followedIDs[shopID] = []
        save()
    }

    /// 记录本次空闲名单里的设备，并同步门店名称
    func remember(_ machines: [LaundryMachineRef], shopName: String) {
        guard let shopID = shop?.id else { return }
        var changed = merge(machines, into: shopID)
        if !shopName.isEmpty, shop?.name != shopName {
            shop?.name = shopName
            changed = true
        }
        if changed { save() }
    }

    private func merge(_ machines: [LaundryMachineRef], into shopID: String) -> Bool {
        var catalog = catalogs[shopID] ?? []
        var changed = false
        for machine in machines {
            if let index = catalog.firstIndex(where: { $0.id == machine.id }) {
                if catalog[index].name != machine.name {
                    catalog[index].name = machine.name
                    changed = true
                }
            } else {
                catalog.append(machine)
                changed = true
            }
        }
        guard changed else { return false }
        catalogs[shopID] = catalog.sorted(by: LaundryMachineLabel.precedes)
        return true
    }

    func applyCloud(_ data: Data, modifiedAt: Date) {
        let current = defaults.data(forKey: Self.storageKey)
        let currentDate = defaults.object(forKey: CloudLaundry.preferencesDateKey) as? Date ?? .distantPast
        guard current == nil || modifiedAt > currentDate || (modifiedAt == currentDate && data != current),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        defaults.set(data, forKey: Self.storageKey)
        defaults.set(modifiedAt, forKey: CloudLaundry.preferencesDateKey)
        shop = stored.shop
        hasPromptedForShop = stored.hasPromptedForShop
        followedIDs = stored.followedIDs
        catalogs = stored.catalogs
    }

    private func save() {
        let stored = Stored(shop: shop, hasPromptedForShop: hasPromptedForShop, followedIDs: followedIDs, catalogs: catalogs)
        if let data = try? JSONEncoder().encode(stored) {
            defaults.set(data, forKey: Self.storageKey)
            let previous = defaults.object(forKey: CloudLaundry.preferencesDateKey) as? Date ?? .distantPast
            defaults.set(max(.now, previous.addingTimeInterval(0.001)), forKey: CloudLaundry.preferencesDateKey)
        }
    }
}

/// 把“南5-1”“南楼5-3”拆成区、楼栋和机号，用于分组与排序；认不出的名称原样放进“其他设备”
private struct LaundryMachineLabel {
    let areaRank: Int
    let building: Int?
    let number: Int?
    let groupKey: String
    let groupTitle: String
    let shortTitle: String

    init(_ name: String) {
        let compact = name.filter { !$0.isWhitespace }
        let range = NSRange(compact.startIndex..., in: compact)
        if let match = Self.pattern.firstMatch(in: compact, range: range),
           let areaRange = Range(match.range(at: 1), in: compact),
           let buildingRange = Range(match.range(at: 2), in: compact),
           let numberRange = Range(match.range(at: 3), in: compact),
           let building = Int(compact[buildingRange]),
           let number = Int(compact[numberRange]) {
            let area = String(compact[areaRange])
            areaRank = area == "南" ? 0 : 1
            self.building = building
            self.number = number
            groupKey = "\(area)-\(building)"
            groupTitle = "\(area)区 \(building) 栋"
            shortTitle = String(number)
        } else {
            areaRank = name.hasPrefix("南") ? 0 : (name.hasPrefix("北") ? 1 : 2)
            building = nil
            number = nil
            groupKey = "other"
            groupTitle = "其他设备"
            shortTitle = name
        }
    }

    static func precedes(_ lhs: LaundryMachineRef, _ rhs: LaundryMachineRef) -> Bool {
        let left = LaundryMachineLabel(lhs.name)
        let right = LaundryMachineLabel(rhs.name)
        if left.areaRank != right.areaRank { return left.areaRank < right.areaRank }
        if left.building != right.building { return (left.building ?? .max) < (right.building ?? .max) }
        if left.number != right.number { return (left.number ?? .max) < (right.number ?? .max) }
        return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }

    private static let pattern = try! NSRegularExpression(pattern: #"^([南北])区?楼?(\d+)(?:栋|号楼|楼)?[-－—_](\d+)号?机?$"#)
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

    @ScaledMetric(relativeTo: .largeTitle) private var countdownSize: CGFloat = 44

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(snapshot.order.machineName ?? "洗衣机")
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
                    HStack(alignment: .lastTextBaseline) {
                        Text(Duration.seconds(remaining).formatted(.time(pattern: .minuteSecond)))
                            .font(.system(size: countdownSize, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                        Spacer(minLength: 8)
                        if let end = snapshot.estimatedCompletionTime {
                            Text("\(end.formatted(date: .omitted, time: .shortened)) 完成")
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
                    report("当前设备未开启实时活动")
                    return
                }
                try await session.startActivity(snapshot)
            } catch {
                report("无法启动实时活动")
            }
        }
    }
    #endif
}

private struct LaundryChip: View {
    let title: String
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
                            let title: String = wait > 0 ? "\(wait) 秒后重发" : (smsSentAt == nil ? "获取验证码" : "重新发送")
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
            } catch {
                message = "验证码发送失败，请检查手机号或改用物联网设备账户网页登录"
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
            } catch {
                message = "登录失败，请检查验证码或改用物联网设备账户网页登录"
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
        List {
            ToolQuery(query: page, load: { page in try await session.authorized { account in
                try await LaundryOrderService().fetchOrders(credential: account, page: page)
            } }) { orders in
                ToolRows(items: orders.items) { order in
                    NavigationLink {
                        List {
                            ToolQuery(query: order.id, load: { id in try await session.authorized {
                                try await LaundryOrderService().fetchOrderDetail(orderID: id, credential: $0)
                            } }) { snapshot in
                                Section {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(snapshot.order.machineName ?? "洗衣机")
                                            .font(.title3.weight(.semibold))
                                        if let shop = snapshot.order.shopName {
                                            Text(shop)
                                                .font(.subheadline)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding(.vertical, 4)
                                }
                                Section {
                                    LabeledContent("功能", value: snapshot.order.machineFunctionName ?? "—")
                                    if let time = snapshot.estimatedCompletionTime {
                                        LabeledContent("预计完成", value: time.formatted(date: .abbreviated, time: .shortened))
                                    }
                                }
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
                        VStack(alignment: .leading, spacing: 4) {
                            Text(order.machineName ?? order.machineFunctionName ?? "洗衣订单")
                                .font(.body.weight(.medium))
                            LaundryMetaRow(items: [order.machineName == nil ? nil : order.machineFunctionName, order.shopName].compactMap { $0 })
                        }
                        .padding(.vertical, 2)
                    }
                }
                ToolPageLinks(previous: page > 1 ? { page -= 1 } : nil,
                              next: orders.nextPage.map { next in { page = next } })
            }
        }
        .fiveEggsGroupedList()
        .navigationTitle("历史订单")
    }
}

/// 一行小字附属信息，用间距分隔
private struct LaundryMetaRow: View {
    let items: [String]

    var body: some View {
        if !items.isEmpty {
            HStack(spacing: 10) {
                ForEach(items.indices, id: \.self) { Text(items[$0]) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
    }
}

extension LaundrySession {
    func authorized<T>(_ operation: (LaundryCredential) async throws -> T) async throws -> T {
        guard let credential else { throw LaundryAuthError.loginRequired }
        let credentialVersion = credentialModifiedAt
        do { return try await operation(credential) }
        catch LaundryAuthError.loginRequired {
            if !Task.isCancelled, credentialModifiedAt == credentialVersion,
               self.credential?.userID == credential.userID {
                await signOut(expired: true)
            }
            throw LaundryAuthError.loginRequired
        }
    }
}

extension LaundrySession {
    func washerCheckout(for goodsID: String) -> WasherCheckout? {
        guard let userID = credential?.userID else { return nil }
        return washerCheckouts[userID]?[goodsID]
    }

    func createWasherCheckout(goodsID: String, skuID: String) async throws {
        try Task.checkCancellation()
        guard let userID = credential?.userID else { throw LaundryAuthError.loginRequired }
        guard washerCheckout(for: goodsID) == nil else { return }
        washerCheckouts[userID, default: [:]][goodsID] = .awaitingOrder
        do {
            let trade = try await authorized {
                try await LaundryDeviceStartService().createTrade(goodsID: goodsID, modeID: skuID, credential: $0)
            }
            washerCheckouts[userID, default: [:]][goodsID] = .created(trade.orderID)
        } catch LaundryAuthError.loginRequired {
            washerCheckouts[userID]?[goodsID] = nil
            throw LaundryAuthError.loginRequired
        }
    }

    func finishWasherCheckout(orderID: String) {
        guard let userID = credential?.userID,
              let entry = washerCheckouts[userID]?.first(where: {
                  if case .created(let id) = $0.value { return id == orderID }
                  return false
              }) else { return }
        washerCheckouts[userID]?[entry.key] = nil
    }

    func scanDevice(_ code: LaundryQRCode) async throws -> LaundryScanDevice {
        let options = try await authorized { credential in
            let options = try await LaundryDeviceStartService().fetchOptions(qrCode: code, credential: credential)
            try Task.checkCancellation()
            guard self.credential?.firstVerifiedAt == credential.firstVerifiedAt,
                  self.credential?.userID == credential.userID else { throw CancellationError() }
            return options
        }
        return LaundryScanDevice(options: options)
    }
}

#if DEBUG
#Preview("物联网设备") {
    NavigationStack {
        LaundryTool(session: LaundrySession(), previewDevice: .example)
    }
}
#endif
