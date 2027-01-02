import SwiftUI
import WebKit
import WUSTFoundation

// MARK: - 主页

struct LaundryTool: View {
    let session: LaundrySession
    var previewDevice: LaundryScanDevice? = nil
    var opensScannerOnAppearance = false

    private typealias Provider = LaundryPreferences.Provider
    @State private var manualProvider: Provider?
    @State private var ujing = SmartLaundryDiscovery()
    @State private var showsPicker = false
    @State private var showsSignIn = false
    @State private var showsScanner = false
    @State private var handledScanShortcut = false
    @State private var opensScannerAfterSignIn = false
    @State private var refreshCount = 0
    @State private var message: String?

    private var provider: Provider {
        // 手动选择优先，快捷方式默认从通用扫码入口进入。
        if let manualProvider { return manualProvider }
        if previewDevice != nil { return .pangguai }
        if opensScannerOnAppearance && session.credential != nil { return .pangguai }
        return session.lastProvider.preferred(pangguaiSignedIn: session.credential != nil,
                                      ujingSignedIn: session.ujingCredential != nil)
    }

    private var activePreferences: LaundryPreferences {
        provider == .ujing ? session.ujingPreferences : session.preferences
    }

    @ViewBuilder private var sections: some View {
        let signedIn = provider == .ujing ? session.ujingCredential != nil : session.credential != nil
        if previewDevice == nil && !signedIn {
            Section {
                LaundryLoginButton(provider: provider) { showsSignIn = true }
            }
        }
        #if os(iOS)
        scanSection
        #else
        if previewDevice != nil || signedIn { scanSection }
        #endif
        if previewDevice != nil {
            Section("我的洗衣房") {
                Label("黄家湖 学生公寓洗衣房", systemImage: "building.2")
                Text("空闲 4 台，共 8 台").foregroundStyle(.secondary)
            }
        } else {
            if signedIn { runningSection }
            if signedIn || provider == .pangguai { roomSections }
            if signedIn {
                if provider == .ujing && !activePreferences.savedWashers.isEmpty { UJingSavedDevices(preferences: session.ujingPreferences) }
                historySection
            }
        }
        if previewDevice == nil {
            Section {
                NavigationLink {
                    LaundryServiceSettings(session: session, provider: Binding(
                        get: { provider },
                        set: { manualProvider = $0 }
                    ), ujing: $ujing)
                } label: {
                    LabeledContent {
                        Text(provider == .ujing ? "U净" : "胖乖生活")
                    } label: {
                        Label("账户与服务", systemImage: "person.crop.circle")
                    }
                }
            }
        }
    }

    var body: some View {
        FiveEggsGroupedPage { sections }
        .navigationTitle("饮水洗衣")
        .onChange(of: provider, initial: true) { _, current in
            guard previewDevice == nil, !opensScannerOnAppearance || manualProvider != nil else { return }
            session.rememberProvider(current)
        }
        .navigationDestination(isPresented: $showsScanner) {
            scannerDestination
        }
        .toolbar {
            #if os(macOS)
            if previewDevice == nil && (provider == .pangguai || session.ujingCredential != nil) {
                ToolbarItem(placement: .primaryAction) {
                    Button("刷新洗衣状态", systemImage: "arrow.clockwise") {
                        Task { await refresh() }
                    }
                    .keyboardShortcut("r", modifiers: .command)
                    .help("刷新洗衣房与正在运行的机器")
                }
            }
            #endif
            if previewDevice == nil && (provider == .pangguai || session.ujingCredential != nil) {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showsPicker = true
                    } label: {
                        Label(activePreferences.shop == nil ? "选择洗衣房" : "更换洗衣房", systemImage: "mappin.and.ellipse")
                    }
                }
            }
        }
        .task(id: provider == .ujing && session.ujingCredential != nil ? session.ujingModifiedAt : nil) {
            if provider == .ujing { await session.refreshUJingRunning() }
        }
        .task(id: session.credential?.userID) {
            if session.credential != nil { await session.refreshRunning() }
        }
        .task {
            if opensScannerOnAppearance {
                guard !handledScanShortcut else { return }
                handledScanShortcut = true
                #if os(iOS)
                showsScanner = true
                #else
                if session.credential != nil || session.ujingCredential != nil {
                    showsScanner = true
                } else {
                    opensScannerAfterSignIn = true
                    showsSignIn = true
                }
                #endif
            }
        }
        .refreshable { await refresh() }
        .onChange(of: session.credential != nil) { _, signedIn in
            if signedIn && provider == .pangguai { showsSignIn = false }
        }
        .sheet(isPresented: $showsPicker) {
            LaundryShopPicker {
                if provider == .ujing {
                    if session.ujingCredential != nil {
                        UJingRooms(service: ujing, session: session, refresh: refreshCount, selection: nil)
                            .id(session.ujingModifiedAt)
                    }
                } else {
                    PangguaiShopChoices(preferences: session.preferences)
                }
            }
        }
        .onChange(of: session.ujingCredential != nil) {
            if provider == .ujing && session.ujingCredential == nil { showsPicker = false }
        }
        .sheet(isPresented: $showsSignIn, onDismiss: {
            guard opensScannerAfterSignIn else { return }
            opensScannerAfterSignIn = false
            showsScanner = provider == .ujing ? session.ujingCredential != nil : session.credential != nil
        }) {
            if provider == .ujing {
                LaundrySignInSheet(target: .ujing(ujing) { credential in
                    try session.setUJingCredential(credential)
                    showsSignIn = false
                })
            } else {
                LaundrySignInSheet(target: .pangguai(session))
            }
        }
        .alert("物联网设备", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好", role: .cancel) { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    @ViewBuilder private var roomSections: some View {
        if let selection = activePreferences.shop {
            if provider == .ujing {
                UJingRooms(service: ujing, session: session, refresh: refreshCount, selection: selection,
                           changeBuilding: { showsPicker = true })
                    .id(selection.id)
                    .id(session.ujingModifiedAt)
            } else {
                LaundryRoomContent(selection: selection, refresh: refreshCount, preferences: activePreferences)
            }
        } else {
            Section { LaundryChooseShopPrompt(isUJing: provider == .ujing) { showsPicker = true } }
        }
    }

    private func refresh() async {
        refreshCount += 1
        if provider == .pangguai { await session.refreshRunning() }
        else { await session.refreshUJingRunning() }
    }

    @ViewBuilder private var scanSection: some View {
        #if !os(iOS)
        if provider == .pangguai { scanLink }
        #else
        scanLink
        #endif
    }

    private var scanLink: some View {
        Section {
            NavigationLink {
                if let previewDevice {
                    LaundryScanView(example: previewDevice)
                } else {
                    scannerDestination
                }
            } label: { scanLabel }
        }
    }

    @ViewBuilder private var scannerDestination: some View {
        #if os(iOS)
        LaundryScanner(session: session, service: ujing, provider: provider) { manualProvider = $0 }
        #else
        LaundryScanView(session: session)
        #endif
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

        #if os(macOS)
        return "导入设备二维码，查看价格与订单"
        #else
        return "识别洗衣机、饮水机和热水设备"
        #endif
    }

    @ViewBuilder private var runningSection: some View {
        let isUJing = provider == .ujing
        let hasOrders = isUJing ? !session.ujingRunning.isEmpty : session.running?.isEmpty == false
        let failure = isUJing ? session.ujingOrderFailure : session.orderFailure
        if hasOrders || failure != nil {
            Section("正在洗衣") {
                if isUJing {
                    ForEach(session.ujingRunning) { order in
                        LaundryRunningCard(source: .ujing(order), session: session) { message = $0 }
                    }
                } else if let running = session.running {
                    ForEach(running, id: \.order.id) { snapshot in
                        LaundryRunningCard(source: .pangguai(snapshot), session: session) { message = $0 }
                    }
                }
                if let failure {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(hasOrders ? "订单刷新失败，显示上次结果" : "订单获取失败")
                            Text(campusErrorMessage(failure)).font(.footnote)
                            if failure.isRetryable { Text("稍后下拉重试").font(.footnote) }
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.triangle")
                    }
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var historySection: some View {
        Section("物联网设备账户") {
            NavigationLink {
                if provider == .ujing {
                    UJingOrders(service: ujing, session: session, version: session.ujingModifiedAt)
                } else {
                    LaundryOrders(session: session)
                }
            } label: {
                Label {
                    Text("历史订单")
                } icon: {
                    Image(systemName: "clock.arrow.circlepath").foregroundStyle(.tint)
                }
            }
        }
    }
}

#if os(iOS)
private struct LaundryScanner: View {
    let session: LaundrySession
    let service: SmartLaundryDiscovery
    let provider: LaundryPreferences.Provider
    let onWasherResolved: (LaundryPreferences.Provider) -> Void
    @State private var scannedProvider: LaundryPreferences.Provider?
    @State private var pendingPangguai: LaundryQRCode?
    @State private var pendingCode: String?
    @State private var needsLogin = false

    var body: some View {
        Group {
            if (scannedProvider ?? provider) == .ujing, session.ujingCredential != nil {
                UJingCheckoutView(session: session, service: service, version: session.ujingModifiedAt,
                                  initialCode: pendingCode, onWasherResolved: { onWasherResolved(.ujing) },
                                  onPangguai: { code in
                                      pendingPangguai = code
                                      scannedProvider = .pangguai
                                  })
                    .id(session.ujingModifiedAt)
                    .onAppear { pendingCode = nil }
            } else {
                LaundryScanView(session: session, initialCode: pendingPangguai,
                                onWasherResolved: { onWasherResolved(.pangguai) }) { code in
                    pendingCode = code
                    if session.ujingCredential != nil { scannedProvider = .ujing }
                    else { needsLogin = true }
                }
                .onAppear { pendingPangguai = nil }
            }
        }
        .sheet(isPresented: $needsLogin, onDismiss: {
            if session.ujingCredential == nil { pendingCode = nil }
        }) {
            LaundrySignInSheet(target: .ujing(service) { credential in
                try session.setUJingCredential(credential)
                needsLogin = false
                scannedProvider = .ujing
            })
        }
    }
}
#endif

private struct LaundryServiceSettings: View {
    let session: LaundrySession
    @Binding var provider: LaundryPreferences.Provider
    @Binding var ujing: SmartLaundryDiscovery

    var body: some View {
        FiveEggsGroupedPage {
            Section("洗衣机") {
                Picker("洗衣机", selection: $provider) {
                    Text("胖乖生活").tag(LaundryPreferences.Provider.pangguai)
                    Text("U净").tag(LaundryPreferences.Provider.ujing)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            Section {
                NavigationLink {
                    FiveEggsGroupedPage {
                        LaundryAccountSection(session: session, provider: .pangguai, ujing: $ujing)
                        LaundryAccountSection(session: session, provider: .ujing, ujing: $ujing)
                        #if os(iOS)
                        Life798Section(session: session)
                        #endif
                    }
                    .navigationTitle("物联网设备账户")
                    .fiveEggsInlineTitle()
                } label: {
                    Label("物联网设备账户", systemImage: "person.crop.circle")
                }
            }
        }
        .navigationTitle("账户与服务")
        .fiveEggsInlineTitle()
    }
}

private struct LaundryAccountSection: View {
    let session: LaundrySession
    let provider: LaundryPreferences.Provider
    @Binding var ujing: SmartLaundryDiscovery
    @State private var showsSignIn = false
    @State private var signingOut = false
    @State private var signOutFailed = false

    private var signedIn: Bool {
        provider == .ujing ? session.ujingCredential != nil : session.credential != nil
    }

    var body: some View {
        Section {
            if signedIn {
                Button(provider == .ujing ? "退出 U净" : "退出胖乖生活", role: .destructive) {
                    signingOut = true
                    Task {
                        defer { signingOut = false }
                        do {
                            switch provider {
                            case .ujing:
                                try session.setUJingCredential(nil)
                                ujing = SmartLaundryDiscovery()
                            case .pangguai:
                                try await session.signOut()
                            }
                        } catch {
                            signOutFailed = true
                        }
                    }
                }
                #if os(macOS)
                .buttonStyle(.plain)
                .foregroundStyle(.red)
                #endif
            } else {
                Button { showsSignIn = true } label: { Text(provider.loginTitle) }
            }
        } header: {
            Text(provider == .ujing ? "U净" : "胖乖生活")
        }
        .disabled(signingOut)
        .onChange(of: signedIn) { _, active in
            if active { showsSignIn = false }
        }
        .sheet(isPresented: $showsSignIn) {
            if provider == .ujing {
                LaundrySignInSheet(target: .ujing(ujing) { try session.setUJingCredential($0) })
            } else {
                LaundrySignInSheet(target: .pangguai(session))
            }
        }
        .alert("退出物联网设备账户失败，请重试。", isPresented: $signOutFailed) {
            Button("好", role: .cancel) {}
        }
    }
}

private extension LaundryPreferences.Provider {
    var loginTitle: LocalizedStringKey {
        self == .ujing ? "登录 U净" : "登录胖乖生活"
    }
}

private struct LaundryLoginButton: View {
    let provider: LaundryPreferences.Provider
    let signIn: () -> Void

    var body: some View {
        Button(action: signIn) {
            HStack(spacing: 12) {
                Image(systemName: "person.crop.circle")
                    .font(.title2)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(provider.loginTitle)
                        .font(.headline)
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
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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

    // Keep request values, credentials and third-party error descriptions out of both logs.
    static func ujing(_ event: StaticString) {
        ujingLine(event.description)
    }

    private static func ujingLine(_ event: String) {
        AppDebug.log("ujing.\(event)")
        record("ujing.\(event)")
    }

    static func ujingFailure(_ step: StaticString, _ error: Error) {
        let reason: String
        switch error {
        case is CancellationError: reason = "cancelled"
        case let error as URLError where error.code == .cancelled: reason = "cancelled"
        case SmartLaundryError.http(let status): reason = "failed HTTP=\(status)"
        case SmartLaundryError.rejected(let code): reason = "failed serviceCode=\(code)"
        case SmartLaundryError.invalidInput: reason = "invalidInput"
        case SmartLaundryError.loginRequired: reason = "loginRequired"
        case SmartLaundryError.verificationRequired: reason = "verificationRequired"
        case SmartLaundryError.response(let failure), let failure as WUSTFailure:
            reason = "failed code=\(failure.code.rawValue) diagnostic=\(failure.diagnosticID)"
        case let error as URLError: reason = "failed networkCode=\(error.errorCode)"
        case let error as SmartLaundryCheckoutError: reason = "checkout.\(error)"
        case let error as SmartLaundryBluetoothError: reason = "bluetooth.\(error)"
        default: reason = "failed type=\(type(of: error))"
        }
        ujingLine("\(step) \(reason)")
    }

    static func ujingRequest<T>(_ step: StaticString, _ work: () async throws -> T) async rethrows -> T {
        do {
            let value = try await AppDebug.measure("ujing.\(step)", work)
            record("ujing.\(step) success")
            return value
        } catch {
            ujingFailure(step, error)
            throw error
        }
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
    var changeBuilding: (() -> Void)?

    @ScaledMetric(relativeTo: .largeTitle) private var numberSize: CGFloat = 56

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(name).font(.headline)
                if let changeBuilding {
                    Spacer()
                    Button("更换楼栋", action: changeBuilding)
                        .font(.subheadline)
                        .buttonStyle(.borderless)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(idleCount.map(String.init) ?? "—").rollingValue()
                    .font(.system(size: numberSize, weight: .bold, design: .rounded))
                    .foregroundStyle((idleCount ?? 0) > 0 ? Color.teal : Color.secondary)
                Text("台空闲")
                    .font(.title3.weight(.medium))
                Spacer(minLength: 8)
                if let totalCount, totalCount >= (idleCount ?? 0) {
                    Text("共 \(totalCount) 台").rollingValue()
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            if isLoading && idleCount == nil {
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

private struct LaundryFollowRow: View {
    let name: String
    let idle: Bool
    let status: Text

    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(idle ? Color.teal : Color.secondary.opacity(0.35))
                .frame(width: 9, height: 9)
            Text(name).foregroundStyle(idle ? .primary : .secondary)
            Spacer(minLength: 8)
            status.rollingValue().font(.subheadline.weight(idle ? .semibold : .regular))
                .foregroundStyle(idle ? Color.teal : Color.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private extension SmartLaundryStore {
    var floorRef: LaundryMachineRef { .init(id: id, name: name) }
}

private struct UJingFollowedFloors: View {
    let floors: [SmartLaundryStore]
    let preferences: LaundryPreferences

    var body: some View {
        let followed = floors.filter { preferences.isFollowing($0.id) }
        let ordered = followed.filter { $0.idleWashers > 0 } + followed.filter { $0.idleWashers == 0 }
        Section {
            ForEach(ordered) { floor in
                LaundryFollowRow(name: floor.name, idle: floor.idleWashers > 0,
                                 status: Text("\(floor.idleWashers) 台空闲"))
                    .swipeActions {
                        Button("取消关注", role: .destructive) { preferences.toggleFollow(floor.floorRef) }
                    }
            }
        } header: {
            HStack {
                Text("关注的楼层")
                Spacer()
                NavigationLink("管理") {
                    FiveEggsGroupedPage {
                        ForEach(floors) { floor in
                            Toggle(isOn: Binding(get: { preferences.isFollowing(floor.id) }, set: { value in
                                if value != preferences.isFollowing(floor.id) { preferences.toggleFollow(floor.floorRef) }
                            })) {
                                Text(floor.name)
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
                .font(.subheadline)
            }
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
                    LaundryFollowRow(name: machine.name, idle: isIdle, status: state.description)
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
        LaundryBuildingHeader(title: group.title, idle: group.machines.count { states[$0.id] == .idle })
    }

    private func tiles(_ group: LaundryMachineGroup) -> some View {
        LaundryTileGrid {
            ForEach(group.machines) { machine in
                LaundryMachineTile(machine: machine, preferences: preferences, state: states[machine.id] ?? .unavailable)
            }
        }
    }
}

private struct LaundryTileGrid<Content: View>: View {
    #if os(macOS)
    @ScaledMetric(relativeTo: .title3) private var tileWidth: CGFloat = 40
    #else
    @ScaledMetric(relativeTo: .title3) private var tileWidth: CGFloat = 60
    #endif
    @ViewBuilder let content: () -> Content

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: tileWidth), spacing: 8)], spacing: 8, content: content)
    }
}

private struct LaundryTileLabel<Detail: View>: View {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.appPalette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    let title: String
    let style: Font.TextStyle
    let highlighted: Bool
    var followed = false
    @ViewBuilder let detail: () -> Detail

    var body: some View {
        let accent = highlighted ? palette.accent(in: colorScheme, contrast: contrast) : Color.secondary
        VStack(spacing: 2) {
            Text(verbatim: title)
                .font(.system(style, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                .minimumScaleFactor(typeSize.isAccessibilitySize ? 1 : 0.6)
                .multilineTextAlignment(.center)
                .foregroundStyle(highlighted || contrast == .increased ? .primary : .secondary)
            detail()
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, minHeight: 52)
        .background(accent.opacity(highlighted ? (followed ? 0.22 : 0.1) : 0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(contrast == .increased ? Color.primary : accent.opacity(highlighted ? 1 : 0.55),
                              lineWidth: followed ? 1.5 : (contrast == .increased ? 1 : 0))
        }
        .overlay(alignment: .topTrailing) {
            if followed {
                Image(systemName: "star.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(contrast == .increased ? Color.primary : Color.orange.opacity(highlighted ? 1 : 0.5))
                    .padding(5)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct LaundryMachineTile: View {
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let machine: LaundryMachineRef
    let preferences: LaundryPreferences
    /// 不可用的设备用淡灰色表示，但仍然显示出来，可以提前关注。
    let state: LaundryMachineState
    private var isIdle: Bool { state == .idle }

    var body: some View {
        let followed = preferences.isFollowing(machine.id)
        let label = LaundryMachineLabel(machine.name)
        let style: Font.TextStyle = label.number == nil ? .footnote : .title3
        Button {
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { preferences.toggleFollow(machine) }
        } label: {
            LaundryTileLabel(title: label.shortTitle, style: style, highlighted: isIdle, followed: followed) {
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
    var isUJing = false
    let choose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: "washer")
                .font(.system(size: 34))
                .foregroundStyle(.teal)
            Text("选择常用洗衣房")
                .font(.title3.weight(.semibold))
            Text(isUJing ? "选择楼栋后，可直接查看各层空闲台数和你关注的楼层。" : "允许定位后会推荐离你最近的一间。选好以后，打开这里就会直接显示它的空闲设备和你关注的洗衣机。")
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

private struct PangguaiShopChoices: View {
    #if os(macOS)
    private let defaultToCampus = true
    #else
    private let defaultToCampus = false
    #endif
    let preferences: LaundryPreferences

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        LaundryNearbySearch(useCampus: defaultToCampus) { search, page in
            if let search {
                LaundryShopResults(
                    search: search,
                    isNearby: search.coordinate != nil,
                    currentID: preferences.shop?.id,
                    page: page
                ) { shop in
                    preferences.select(LaundryShopSelection(id: shop.id, name: shop.name, coordinate: search.coordinate,
                                                            page: search.page, machineCount: shop.machineCount))
                    dismiss()
                }
            }
        }
    }
}

private struct LaundryShopPicker<Choices: View>: View {
    @Environment(\.dismiss) private var dismiss
    @ViewBuilder let choices: () -> Choices

    var body: some View {
        NavigationStack {
            List {
                choices()
            }
            .fiveEggsGroupedList()
            .navigationTitle("选择洗衣房")
            .fiveEggsSheetTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 560, minHeight: 400, idealHeight: 540)
        #endif
    }
}

private struct LaundryNearbySearch<Results: View>: View {
    @Environment(\.openURL) private var openURL
    /// nil 表示仍在定位
    @State private var location: LaundryLocationResult?
    @State var useCampus: Bool
    var selection: LaundryShopSelection? = nil
    @ViewBuilder let results: (LaundryShopSearch?, Binding<Int>) -> Results
    @State private var page = 1
    @State private var locateAttempt = 0
    @State private var locating: Task<LaundryLocationResult, Never>?

    private var searchCoordinate: LaundryCoordinate? { useCampus ? nil : location?.coordinate }

    var body: some View {
        let currentPage = max(selection?.page ?? 1, page)
        let search = useCampus || location != nil ? LaundryShopSearch(coordinate: searchCoordinate, page: currentPage) : nil
        Group {
            if selection == nil { Section { locationStatus } }
            results(search, $page)
        }
        .task(id: locateAttempt) {
            guard !useCampus, location == nil else { return }
            // Group 中的多个楼层可能同时出现，整页只发起一次定位。
            let task = locating ?? Task { await LaundryLocator().locate() }
            locating = task
            let result = await task.value
            guard !Task.isCancelled else { return }
            locating = nil
            page = selection?.page ?? 1
            location = result
        }
    }

    @ViewBuilder private var locationStatus: some View {
        if useCampus {
            statusRow("正在显示黄家湖校区附近", systemImage: "building.columns", actionTitle: "用我的位置") {
                useCampus = false
                page = 1
                if location?.coordinate == nil {
                    location = nil
                    locateAttempt += 1
                }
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
                location = nil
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

private struct LaundryBuildingHeader: View {
    let title: String
    let idle: Int

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Text("\(idle) 台空闲").rollingValue()
        }
    }
}

private struct UJingRooms: View {
    let service: SmartLaundryDiscovery
    let session: LaundrySession
    let refresh: Int
    let selection: LaundryShopSelection?
    var changeBuilding: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    private var preferences: LaundryPreferences { session.ujingPreferences }

    private struct Listing: Sendable {
        let coordinate: LaundryCoordinate?
        let refresh: Int
        let stores: [SmartLaundryStore]
        let last: SmartLaundryStorePage
    }

    @State private var previous: Listing?
    @State private var retry = 0

    var body: some View {
        LaundryNearbySearch(useCampus: selection?.useCampus == true, selection: selection) { search, page in
            if let search { query(search, page: page) }
            else { lastRooms }
        }
    }

    private func query(_ search: LaundryShopSearch, page: Binding<Int>) -> some View {
        let version = session.ujingModifiedAt
        return ToolQuery(
            query: search, load: stores,
            store: { _, listing, _ in
                guard selection != nil else { return }
                session.rememberUJingRooms(listing.stores, isNearby: listing.coordinate != nil, version: version)
            },
            refreshID: refresh &+ retry, compactErrors: true,
            content: { listingContent($0, loading: false, page: page) },
            loadingContent: { listingContent($0, loading: $1, page: page) }
        )
        .onChange(of: search.coordinate) {
            previous = nil
        }
    }

    @ViewBuilder private var lastRooms: some View {
        if let selection {
            if let cached = session.lastUJingRooms, cached.stores.contains(where: { $0.id == selection.id }) {
                buildingSections(cached.stores, isNearby: cached.isNearby, page: selection.page)
            } else {
                Section {
                    LaundryRoomHero(name: selection.name.isEmpty ? String(localized: "我的洗衣房") : selection.name,
                                    idleCount: nil, totalCount: selection.machineCount, isLoading: true,
                                    changeBuilding: changeBuilding)
                }
            }
        }
    }

    @ViewBuilder private func listingContent(_ result: Listing?, loading: Bool, page: Binding<Int>) -> some View {
        if let listing = result ?? previous, result != nil || listing.last.nextPage == page.wrappedValue {
            buildingSections(listing.stores, isNearby: listing.coordinate != nil, page: page.wrappedValue)
            if let result, !listing.stores.contains(where: { $0.id == selection?.id }) {
                if case .failed(let error) = result.last.continuation {
                    continuationIssue(error.localizedDescription)
                } else if case .networkFailure(let code) = result.last.continuation {
                    continuationIssue(URLError(code).localizedDescription)
                } else if let next = result.last.nextPage, next > max(page.wrappedValue, selection?.page ?? 1) {
                    Button("加载更多洗衣房") {
                        previous = result
                        page.wrappedValue = next
                    }
                    .disabled(loading)
                }
            }
        } else if let selection, loading || session.lastUJingRooms?.stores.contains(where: { $0.id == selection.id }) == true {
            lastRooms
        } else if loading {
            Section("附近的洗衣房") {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在获取洗衣机状态").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func continuationIssue(_ message: String) -> some View {
        Section {
            HStack {
                VStack(alignment: .leading) {
                    Text("无法确认是否还有洗衣房")
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("重试") { retry += 1 }
            }
        }
    }

    private func prefix(for search: LaundryShopSearch) -> Listing? {
        guard let previous, previous.coordinate == search.coordinate, previous.refresh == refresh,
              previous.last.nextPage == search.page else { return nil }
        return previous
    }

    private func stores(_ search: LaundryShopSearch) async throws -> Listing {
        // 加载更多时沿用已显示的门店，手动刷新时重新取得已展开范围的状态。
        let prefix = prefix(for: search)
        var items = prefix?.stores ?? []
        var number = prefix?.last.nextPage ?? 1
        while true {
            let seen = Set(items.map(\.id))
            let page = try await session.authorizedUJing("stores") { credential in
                if let coordinate = search.coordinate {
                    return try await service.fetchNearbyStorePage(
                        credential: credential, latitude: coordinate.latitude, longitude: coordinate.longitude,
                        page: number, excludingStoreIDs: seen)
                }
                return try await service.fetchNearbyStorePage(credential: credential, page: number,
                                                              excludingStoreIDs: seen)
            }
            LaundryDiagnostics.record("ujing.stores page=\(number) nearby=\(search.coordinate != nil) count=\(page.stores.count) more=\(page.nextPage != nil)")
            items.append(contentsOf: page.stores)
            guard let next = page.nextPage, next > number, next <= search.page else {
                return Listing(coordinate: search.coordinate, refresh: refresh, stores: items, last: page)
            }
            number = next
        }
    }

    @ViewBuilder private func buildingSections(_ stores: [SmartLaundryStore], isNearby: Bool, page: Int) -> some View {
        let rooms = stores.map {
            LaundryRoomOrder(name: $0.name, distance: $0.distanceMeters, idle: $0.idleWashers, total: $0.totalWashers)
        }
        let buildings = LaundryRoomOrder.buildings(for: rooms)
        // 用真实门店 ID 恢复选择，避免换位置后误选同名楼栋。
        let current = buildings.first { building in
            building.indices.contains { stores[$0].id == preferences.shop?.id }
        }
        if let selection {
            if let current {
                let floors = current.indices.map { stores[$0] }
                Section {
                    LaundryRoomHero(name: current.id, idleCount: current.idle, totalCount: current.total,
                                    isLoading: false, changeBuilding: changeBuilding)
                }
                if floors.contains(where: { preferences.isFollowing($0.id) }) {
                    UJingFollowedFloors(floors: floors, preferences: preferences)
                }
                UJingFloorSection(floors: floors, preferences: preferences)
            } else {
                Section {
                    LaundryRoomHero(name: selection.name.isEmpty ? String(localized: "我的洗衣房") : selection.name,
                                    idleCount: nil, totalCount: selection.machineCount, isLoading: false,
                                    changeBuilding: changeBuilding)
                } footer: {
                    Text("附近未找到常用楼栋，请用右上角的定位按钮重新选择洗衣房。")
                }
            }
        } else if buildings.isEmpty {
            Section("附近的洗衣房") { Text("暂无记录").foregroundStyle(.secondary) }
        } else {
            LaundryShopList(shops: buildings, page: 1) { building, featured in
                Button {
                    guard let index = building.indices.first else { return }
                    let id = current?.id == building.id ? preferences.shop?.id ?? stores[index].id : stores[index].id
                    session.rememberUJingRooms(stores, isNearby: isNearby, version: session.ujingModifiedAt)
                    preferences.select(.init(id: id, name: building.id, coordinate: nil, page: page,
                                             machineCount: building.total, useCampus: !isNearby))
                    dismiss()
                } label: {
                    LaundryShopOption(name: building.id, free: building.idle, total: building.total,
                                      featured: featured, isNearby: isNearby, isCurrent: current?.id == building.id)
                }
            }
        }
    }
}

private struct UJingFloorSection: View {
    let floors: [SmartLaundryStore]
    let preferences: LaundryPreferences
    @State private var selectedID: String?

    var body: some View {
        Section {
            ForEach(floors) { store in
                let expanded = selectedID == store.id
                let followed = preferences.isFollowing(store.id)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        if store.storeInfo.count > 1 {
                            Button {
                                selectedID = expanded ? nil : store.id
                            } label: {
                                UJingFloorLabel(store: store, expanded: expanded)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint(expanded ? Text("收起") : Text("查看楼层详情"))
                        } else {
                            UJingFloorLabel(store: store, expanded: nil)
                        }
                        Button {
                            preferences.toggleFollow(store.floorRef)
                        } label: {
                            Image(systemName: followed ? "star.fill" : "star")
                                .foregroundStyle(followed ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(followed ? Text("取消关注") : Text("关注楼层"))
                        .accessibilityValue(store.name)
                    }
                    if expanded && store.storeInfo.count > 1 {
                        ToolRows(items: store.storeInfo) { info in
                            let name = info.isWasher && (info.name == nil || info.name == "洗")
                                ? String(localized: "洗衣机") : info.name ?? String(localized: "其他设备")
                            LabeledContent(name) {
                                Text("空闲 \(info.idle) 台，共 \(info.total) 台").rollingValue()
                            }
                            .font(.subheadline)
                        }
                    }
                }
            }
        }
    }
}

private struct UJingFloorLabel: View {
    let store: SmartLaundryStore
    let expanded: Bool?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                title
                Spacer(minLength: 10)
                counts.fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) {
                title
                counts
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(store.name)
        .accessibilityValue("空闲 \(store.idleWashers) 台，共 \(store.totalWashers) 台")
    }

    private var title: some View {
        HStack(spacing: 6) {
            if let floor = LaundryRoomOrder.location(store.name).floor {
                Text("\(floor) 楼")
            } else {
                Text(store.name)
            }
            if let expanded {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .font(.headline)
    }

    private var counts: some View {
        let available = store.idleWashers > 0
        return HStack(spacing: 10) {
            Text("\(store.idleWashers) 台空闲").rollingValue()
                .fontWeight(.semibold)
                .foregroundStyle(available ? Color.teal : Color.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background((available ? Color.teal : Color.secondary).opacity(0.1), in: Capsule())
            Text("共 \(store.totalWashers) 台").rollingValue().foregroundStyle(.secondary)
        }
        .font(.subheadline)
        .monospacedDigit()
    }
}

private struct LaundryShopList<Shop, Row: View>: View {
    let shops: [Shop]
    let page: Int
    @ViewBuilder let row: (Shop, Bool) -> Row

    var body: some View {
        let featured = page == 1 ? shops.first : nil
        let others = featured == nil ? shops : Array(shops.dropFirst())
        if let featured {
            Section { row(featured, true) }
        }
        if featured == nil || !others.isEmpty {
            Section {
                ToolRows(items: others) { row($0, false) }
            } header: {
                Text(featured == nil ? "附近的洗衣房" : "其他洗衣房")
            }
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
            LaundryShopList(shops: shops.items, page: search.page) { shop, featured in
                Button { choose(shop) } label: {
                    LaundryShopOption(name: shop.name, free: shop.freeMachine, total: shop.machineCount,
                                      featured: featured, isNearby: isNearby, isCurrent: shop.id == currentID)
                }
            }
            ToolPageLinks(previous: page > 1 ? { page -= 1 } : nil,
                          next: !shops.items.isEmpty && shops.total > 0 && page <= (shops.total - 1) / 10 ? { page += 1 } : nil)
        }
    }
}

private struct LaundryShopOption: View {
    let name: String
    let free: Int?
    let total: Int?
    let featured: Bool
    let isNearby: Bool
    let isCurrent: Bool

    var body: some View {
        if featured {
            LaundryFeaturedShop(name: name, free: free, total: total, isNearby: isNearby, isCurrent: isCurrent)
        } else {
            LaundryShopRow(name: name, free: free, total: total, isCurrent: isCurrent)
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
                Text(freeText).rollingValue()
                    .font(.system(.largeTitle, design: .rounded).weight(.bold))
                    .foregroundStyle((free ?? 0) > 0 ? Color.teal : Color.secondary)
                Text("台空闲")
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                if let total {
                    Text("共 \(total) 台").rollingValue()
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
                    Text("空闲 \(freeText) 台").rollingValue()
                        .foregroundStyle((free ?? 0) > 0 ? Color.teal : Color.secondary)
                    if let total {
                        Text("共 \(total) 台").rollingValue()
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
    enum Source {
        case pangguai(LaundryOrderSnapshot)
        case ujing(SmartLaundryOrder)
    }
    let source: Source

    private var timer: (id: String, title: String, shop: String?, end: Date?, completion: Date?, status: String?) {
        switch source {
        case .pangguai(let snapshot):
            (snapshot.order.id, snapshot.order.machineName ?? String(localized: "洗衣机"),
             snapshot.order.shopName, snapshot.estimatedEnd, snapshot.estimatedCompletionTime, nil)
        case .ujing(let order):
            (order.activityID(version: session.ujingModifiedAt), order.machineTitle,
             order.storeName, order.estimatedEndTime, order.estimatedEndTime, order.statusRemark)
        }
    }
    let session: LaundrySession
    let report: (String) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .largeTitle) private var countdownSize: CGFloat = 44

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(timer.title)
                        .font(.headline)
                    if let shop = timer.shop {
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
        if let deadline = timer.end {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let remaining = Int(ceil(deadline.timeIntervalSince(context.date)))
                if remaining > 0 {
                    let layout = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                        : AnyLayout(HStackLayout(alignment: .lastTextBaseline))
                    layout {
                        Text(Duration.seconds(remaining).formatted(.time(pattern: .minuteSecond))).rollingValue()
                            .font(.system(size: countdownSize, weight: .semibold, design: .rounded))
                        if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
                        if let end = timer.completion {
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
        } else if let status = timer.status {
            Text(status).foregroundStyle(.secondary)
        } else {
            Text("等待订单确认或暂无预计时间")
                .foregroundStyle(.secondary)
        }
    }

    #if os(iOS)
    @ViewBuilder private var liveActivityButton: some View {
        if session.trackedOrderIDs.contains(timer.id) {
            Button {
                Task { await session.stopActivity(timer.id) }
            } label: {
                LaundryChip(title: "停止实时活动", systemImage: "stop.fill", tint: .secondary)
            }
            .buttonStyle(.borderless)
        } else if (timer.end ?? .distantPast) > .now {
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
                switch source {
                case .pangguai(let snapshot): try await session.startActivity(snapshot)
                case .ujing(let order): try await session.startActivity(order)
                }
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

struct LaundrySignInSheet: View {
    enum Target {
        #if os(iOS)
        case life798(LaundrySession)
        #endif
        case pangguai(LaundrySession)
        case ujing(SmartLaundryDiscovery, (SmartLaundryCredential) throws -> Void)
    }
    let target: Target
    private var loginTitle: LocalizedStringKey {
        switch target {
        case .pangguai: LaundryPreferences.Provider.pangguai.loginTitle
        case .ujing: LaundryPreferences.Provider.ujing.loginTitle
        #if os(iOS)
        case .life798: "登录慧生活798"
        #endif
        }
    }

    private var supportsWebLogin: Bool {
        if case .pangguai = target { return true }
        return false
    }

    @ViewBuilder private var disclosure: some View {
        #if os(iOS)
        if case .life798 = target {
            Text("手机号和验证码将发送给慧生活798。登录凭据仅在本机加密保存。")
        } else { syncedDisclosure }
        #else
        syncedDisclosure
        #endif
    }

    private var syncedDisclosure: Text {
        let name = supportsWebLogin ? String(localized: "胖乖生活") : String(localized: "U净")
        return Text("手机号和验证码将发送给 \(name)。登录凭据在本机加密保存，开启 iCloud 同步中的「物联网设备账户」后会加密同步。")
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var phone = ""
    @State private var code = ""
    @State private var smsSentAt: Date?
    @State private var busy = false
    @State private var showsWebLogin = false
    @State private var message: String?
    private enum Field { case phone, code }
    @FocusState private var focus: Field?
    private var canSignIn: Bool { !busy && smsSentAt != nil && !trimmedCode.isEmpty }

    private var trimmedPhone: String { phone.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedCode: String { code.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ContentSizedSheet {
            ScrollView {
                VStack(spacing: 16) {
                    VStack(spacing: 12) {
                        LoginInputRow(systemImage: "phone.fill", isFocused: focus == .phone) {
                            TextField("手机号", text: $phone)
                                #if !os(macOS)
                                .keyboardType(.phonePad)
                                #endif
                                .textContentType(.telephoneNumber)
                                .focused($focus, equals: .phone)
                                .disabled(busy)
                        }
                        LoginInputRow(systemImage: "message.fill", isFocused: focus == .code) {
                            TextField("验证码", text: $code)
                                #if !os(macOS)
                                .keyboardType(.numberPad)
                                #endif
                                .textContentType(.oneTimeCode)
                                .focused($focus, equals: .code)
                                .disabled(busy)
                        } accessory: {
                            if !typeSize.isAccessibilitySize {
                                Divider().frame(height: 22)
                                sendCodeButton
                            }
                        }
                        if typeSize.isAccessibilitySize {
                            sendCodeButton
                                .frame(maxWidth: .infinity, alignment: .trailing)
                        }
                        Button(action: signIn) {
                            if busy { ProgressView().tint(.white) } else { Text("登录") }
                        }
                        .buttonStyle(LoginPrimaryButtonStyle(isLoading: busy, isActive: canSignIn))
                        .disabled(!canSignIn)
                        .padding(.top, 4)
                    }
                    .textFieldStyle(.plain)
                    disclosure
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if supportsWebLogin {
                        Button("改用网页登录") { showsWebLogin = true }
                            .font(.subheadline.weight(.medium))
                            .buttonStyle(.borderless)
                            .disabled(busy)
                            .accessibilityHint("遇到人机验证时会自动打开网页登录。")
                    }
                }
                .frame(maxWidth: 460)
                .padding(.horizontal, 24)
                .padding(.top, 16)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity)
            }
            #if os(iOS)
            .scrollBounceBehavior(.basedOnSize)
            #endif
            .background(AppPaletteBackground())
            .navigationTitle(loginTitle)
            .fiveEggsSheetTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(busy)
                }
            }
            .interactiveDismissDisabled(busy)
            .onChange(of: phone) { smsSentAt = nil; code = "" }
            .sheet(isPresented: $showsWebLogin) {
                LaundryWebSignIn { credential in
                    guard case .pangguai(let session) = target else { return }
                    try session.signIn(credential)
                    showsWebLogin = false
                }
            }
            .alert(loginTitle, isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("好", role: .cancel) { message = nil }
            } message: {
                Text(message ?? "")
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, idealWidth: 500, minHeight: 370, idealHeight: 420)
        #endif
    }

    private var canSend: Bool {
        guard !busy, !trimmedPhone.isEmpty else { return false }
        #if os(iOS)
        if case .life798 = target {
            return trimmedPhone.utf8.count == 11 && trimmedPhone.utf8.allSatisfy { (48...57).contains($0) }
        }
        #endif
        return true
    }

    private var sendCodeButton: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let wait = resendWait(at: context.date)
            let title: LocalizedStringKey = wait > 0 ? "\(wait)s" : (smsSentAt == nil ? "获取验证码" : "重新发送")
            Button(title, action: sendSMS)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .buttonStyle(.borderless)
                .disabled(!canSend || wait > 0)
        }
    }

    private func resendWait(at date: Date) -> Int {
        guard let smsSentAt else { return 0 }
        return max(0, 60 - Int(date.timeIntervalSince(smsSentAt)))
    }

    private func sendSMS() {
        guard canSend, resendWait(at: .now) == 0 else { return }
        busy = true
        let number = trimmedPhone
        Task {
            defer { busy = false }
            do {
                switch target {
                #if os(iOS)
                case .life798(let session):
                    let key = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10))
                    let data = try await session.life798.captcha(key: key)
                    let answer: String
                    do {
                        answer = try await UtilityCaptchaRecognizer().recognize(imageData: data)
                    } catch is UtilityCaptchaRecognitionError {
                        message = String(localized: "验证未完成，请重新获取短信验证码。")
                        return
                    }
                    try Task.checkCancellation()
                    try await session.life798.sendSMS(phone: number, answer: answer, key: key)
                    code = ""
                #endif
                case .pangguai: try await LaundryAuthService().sendSMSCode(to: number)
                case .ujing(let service, _):
                    try await LaundryDiagnostics.ujingRequest("sms") { try await service.sendSMSCode(to: number) }
                }
                if number == trimmedPhone {
                    smsSentAt = .now
                    focus = .code
                }
            } catch where WUSTOperation.deviceLogin.failure(for: error).code == .captchaRequired {
                showsWebLogin = true
            } catch let failure as WUSTFailure {
                message = campusErrorMessage(failure)
            } catch {
                guard !campusReadCancelled(error) else { return }
                message = !supportsWebLogin ? campusErrorMessage(error) : String(localized: "验证码发送失败，请检查手机号或改用物联网设备账户网页登录")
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
                switch target {
                #if os(iOS)
                case .life798(let session):
                    let credential = try await session.life798.login(phone: number, sms: sms)
                    try Task.checkCancellation()
                    if session.life798Credential == nil { try session.setLife798Credential(credential) }
                    dismiss()
                #endif
                case .pangguai(let session):
                    let credential = try await LaundryAuthService().login(phone: number, smsCode: sms)
                    try session.signIn(credential)
                case .ujing(let service, let complete):
                    let credential = try await LaundryDiagnostics.ujingRequest("login") {
                        try await service.login(mobile: number, code: sms)
                    }
                    try complete(credential)
                }
                code = ""
                smsSentAt = nil
            } catch where WUSTOperation.deviceLogin.failure(for: error).code == .captchaRequired {
                showsWebLogin = true
            } catch let failure as WUSTFailure {
                message = campusErrorMessage(failure)
            } catch {
                guard !campusReadCancelled(error) else { return }
                message = !supportsWebLogin ? campusErrorMessage(error) : String(localized: "登录失败，请检查验证码或改用物联网设备账户网页登录")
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
        ViewportNavigationSheet {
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

struct OrderHistoryPage: Sendable {
    struct Preview: Sendable {
        let page: Int
        let version: Date
        let orders: [SmartLaundryOrder]
        let fetched = ContinuousClock.now
    }

    let orders: [SmartLaundryOrder]
    let hasMore: Bool?
    let next: Preview?

    static func load(_ page: Int, version: Date, candidate: Preview?,
                     fetch: (Int, Int) async throws -> [SmartLaundryOrder]) async throws -> Self {
        let size = 10
        let items: [SmartLaundryOrder]
        if !CampusSession.isManualRefresh, let candidate, candidate.page == page,
           candidate.version == version, candidate.fetched.duration(to: .now) < .seconds(60) {
            items = candidate.orders
        } else {
            items = try await fetch(page, size)
        }
        var nextPage: Preview?
        var seen = Set<String>()
        let unique = items.filter { seen.insert($0.id).inserted }
        var more: Bool? = false
        if items.count == size {
            do {
                let next = try await fetch(page + 1, size)
                more = next.contains { !seen.contains($0.id) }
                if more == true { nextPage = Preview(page: page + 1, version: version, orders: next) }
            } catch where WUSTOperation.laundryLogin.failure(for: error).code == .expired {
                throw SmartLaundryError.loginRequired
            } catch {
                LaundryDiagnostics.ujingFailure("historyNextPage", error)
                try Task.checkCancellation()
                more = nil
            }
        }
        return Self(orders: unique, hasMore: more, next: nextPage)
    }
}

private struct UJingOrders: View {
    let service: SmartLaundryDiscovery
    let session: LaundrySession
    let version: Date
    @State private var page = 1

    @State private var retry = 0

    @State private var preview: OrderHistoryPage.Preview?

    private func history(_ page: Int) async throws -> OrderHistoryPage {
        guard session.ujingModifiedAt == version else { throw CancellationError() }
        let candidate = preview
        preview = nil
        return try await session.authorizedUJing("history") { credential in
            try await OrderHistoryPage.load(page, version: version, candidate: candidate) { number, size in
                try await service.fetchHistoryOrders(credential: credential, page: number, size: size)
            }
        }
    }

    var body: some View {
        FiveEggsGroupedPage {
            if session.ujingCredential != nil, session.ujingModifiedAt == version {
                ToolQuery(query: page, load: history, refreshID: retry) { result in
                    if result.orders.isEmpty { Text("暂无记录").foregroundStyle(.secondary) }
                    ForEach(result.orders) { order in
                        NavigationLink {
                            FiveEggsGroupedPage {
                                if session.ujingCredential != nil, session.ujingModifiedAt == version {
                                    ToolQuery(query: order.id, load: { id in
                                        try await session.authorizedUJing("orderDetail") {
                                            guard let identifier = WUSTIdentifier<SmartLaundryOrder>(id) else {
                                                throw WUSTOperation.laundryOrder.failure(for: WUSTFailureReason.format)
                                            }
                                            return try await service.fetchOrderDetail(identifier: identifier, credential: $0)
                                        }
                                    }) { detail in
                                        Section {
                                            LaundryOrderRow(title: detail.machineTitle,
                                                            metadata: [detail.storeName ?? order.storeName].compactMap { $0 },
                                                            createdAt: detail.createdAt ?? order.createdAt)
                                        }
                                        Section {
                                            if let status = detail.statusRemark ?? order.statusRemark {
                                                LabeledContent("状态", value: status)
                                            }
                                            if let number = detail.deviceNo ?? order.deviceNo {
                                                LabeledContent("机号", value: number)
                                            }
                                            if let time = detail.estimatedEndTime {
                                                LabeledContent("预计完成", value: time.formatted(date: .abbreviated, time: .shortened))
                                            }
                                        }
                                        .modifier(AccessibleDetailLayout())
                                    }
                                } else { Text("请重新登录 U净") }
                            }
                            .navigationTitle("订单详情")
                            .fiveEggsInlineTitle()
                        } label: {
                            LaundryOrderRow(title: order.machineTitle, metadata: [order.storeName, order.statusRemark].compactMap { $0 },
                                            createdAt: order.createdAt)
                        }
                    }
                    if result.hasMore == nil {
                        HStack {
                            Text("无法确认是否还有订单").foregroundStyle(.secondary)
                            Spacer()
                            Button("重试") { retry += 1 }
                        }
                    }
                    ToolPageLinks(previous: page > 1 ? { page -= 1 } : nil, next: result.hasMore == true ? {
                        preview = result.next
                        page += 1
                    } : nil)
                }
            } else { Text("请重新登录 U净") }
        }
        .navigationTitle("历史订单")
    }
}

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
                                guard let identifier = WUSTIdentifier<LaundryOrder>(id) else {
                                    throw WUSTOperation.deviceRead.failure(for: WUSTFailureReason.format)
                                }
                                return try await LaundryOrderService().fetchOrderDetail(identifier: identifier, credential: $0)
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
    let title: String
    let metadata: [String]
    let createdAt: Date?

    init(order: LaundryOrder) {
        self.init(title: order.displayTitle, metadata: [order.machineName == nil ? nil : order.machineFunctionName,
                                                        order.shopName].compactMap { $0 }, createdAt: order.createdAt)
    }

    init(title: String, metadata: [String], createdAt: Date?) {
        self.title = title
        self.metadata = metadata
        self.createdAt = createdAt
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.body.weight(.medium))
            LaundryMetaRow(items: metadata)
            if let createdAt {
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
