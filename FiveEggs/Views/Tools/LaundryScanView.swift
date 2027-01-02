#if os(macOS)
import UniformTypeIdentifiers
#else
import PhotosUI
#endif
import SwiftUI
import WUSTFoundation

#if os(iOS)
import AVFoundation
import UIKit
import Vision
import VisionKit
#endif

enum WaterUsagePolling {
    static let drinkingWater: Duration = .seconds(1)
    static let shower: Duration = .seconds(3)

    @MainActor static func run(every interval: Duration, _ update: () async -> Bool) async {
        while !Task.isCancelled {
            let next = ContinuousClock.now.advanced(by: interval)
            guard await update() else { return }
            do { try await Task.sleep(until: next, clock: .continuous) }
            catch { return }
        }
    }
}

#if os(iOS)
@MainActor @Observable
final class WaterBackgroundTime {
    private var identifier: UIBackgroundTaskIdentifier = .invalid
    var granted: Bool { identifier != .invalid }

    func update(needed: Bool) {
        guard needed else { end(); return }
        guard !granted else { return }
        identifier = UIApplication.shared.beginBackgroundTask(withName: "Finish water settlement") { [weak self] in
            LaundryDiagnostics.record("water background time expired")
            self?.end()
        }
        LaundryDiagnostics.record("water background time granted=\(granted)")
    }

    func end() {
        guard granted else { return }
        let current = identifier
        identifier = .invalid
        UIApplication.shared.endBackgroundTask(current)
    }
}
#endif

struct LaundryScanDevice {
    struct Mode: Identifiable {
        let id: String
        let name: String
        let feature: String?
        let price: String
    }

    private let showerCategory: Bool
    var isShower: Bool { showerCategory && !isHairDryer }
    let remoteEndGoodsID: String?
    let goodsID: String?
    let name: String
    let location: String?
    let categoryName: String?
    let modes: [Mode]

    var isWasher: Bool { symbolName == "washer" && !isShower }

    var isDrinkingWater: Bool { symbolName == "mug" }
    var isWaterDevice: Bool { isShower || isDrinkingWater }

    var modeTitle: LocalizedStringKey {
        if isShower || isDrinkingWater { return "用水规格" }
        return symbolName == "washer" ? "洗衣模式" : "设备模式"
    }

    private var isHairDryer: Bool {
        [categoryName, name].compactMap { $0 }.contains { $0.contains("吹风") || $0.contains("风筒") }
    }

    var symbolName: String {
        let labels = [categoryName, name].compactMap { $0 }
        if isHairDryer { return "wind" }
        if labels.contains(where: { $0.contains("烘干") || $0.contains("干衣机") }) { return "dryer" }
        for label in labels {
            if label.contains("直饮水") || label.contains("饮水") { return "mug" }
            if label.contains("洗衣机") || label == "洗衣" { return "washer" }
            if label.contains("热水") || label.contains("淋浴") { return "shower" }
        }
        if location?.contains("饮水") == true { return "mug" }
        if location?.contains("热水") == true { return "shower" }
        return "qrcode"
    }

    init(options: LaundryDeviceOptions) {
        showerCategory = (options.device.categoryCode ?? options.scannedDevice.categoryCode) == "08"
        remoteEndGoodsID = options.device.supportAppUserFinish == true ? options.device.goodsID : nil
        goodsID = options.device.goodsID
        name = options.device.name
        location = options.device.organizationName
        categoryName = options.scannedDevice.categoryName
        modes = options.modes.map { Mode(id: $0.id, name: $0.name, feature: $0.feature, price: $0.price) }
    }

    static let example = LaundryScanDevice(
        name: "洗衣机 08", location: "黄家湖 学生公寓洗衣房",
        modes: [
            .init(id: "quick", name: "标准快洗", feature: "约 25 分钟", price: "3.00"),
            .init(id: "normal", name: "标准洗", feature: "约 40 分钟", price: "4.00"),
            .init(id: "large", name: "大件洗", feature: "约 55 分钟", price: "6.00")
        ]
    )

    static let exampleDrinkingWater = LaundryScanDevice(
        name: "直饮水机 03", location: "黄家湖 学生公寓",
        modes: [.init(id: "water", name: "常温水", feature: "按用量结算", price: "0.30")]
    )

    static let exampleShower = LaundryScanDevice(
        name: "热水淋浴 06", location: "黄家湖 学生公寓",
        modes: [.init(id: "shower", name: "热水淋浴", feature: "按用量结算", price: "1.20")]
    )

    static func reviewWasher(_ name: String, room: String) -> Self {
        Self(name: name, location: "黄家湖 " + room, modes: example.modes)
    }

    private init(name: String, location: String?, modes: [Mode]) {
        showerCategory = false
        remoteEndGoodsID = nil
        goodsID = nil
        self.name = name
        self.location = location
        categoryName = nil
        self.modes = modes
    }
}

struct LaundryScanView: View {
    @Environment(\.scenePhase) private var scenePhase
    private var onWasherResolved: (() -> Void)?
    private var opensCamera = true
    #if os(iOS)
    @State private var dispenser: UtilityDevice?
    #endif
    private let onUJing: ((String) -> Void)?
    private let resolve: ((LaundryQRCode) async throws -> LaundryScanDevice)?
    private let session: LaundrySession?
    @Environment(ReviewDemoState.self) private var review: ReviewDemoState?
    private let isExample: Bool
    @State private var device: LaundryScanDevice?
    @State private var officialDeviceURL: URL?
    @State private var createsWasherOrder = false
    @State private var washerOrderIssue: LocalizedStringKey?
    @State private var selectedMode: String?
    #if os(macOS)
    @State private var showsPaste = AppDebug.enabled
    @State private var showsImageImporter = false
    @State private var isReceivingImage = false
    #endif
    @State private var request: ScanRequest?
    @State private var simulatedEnd: Date?
    @State private var simulatedSettlement = false
    @State private var simulatedActivityUnavailable = false
    @State private var unlockTaskID: UUID?
    @State private var unlockReceipt: ShowerUnlockReceipt?
    @State private var unlockAttempted = false
    @State private var pendingWater: DeviceAttempt.Record?
    @State private var checkingWater = false
    @State private var recoveredWaterOrder: String?
    @State private var unlockConfirmed = false
    @State private var waterEndState: WaterEndState?
    @State private var waterAction: WaterAction?
    @State private var waterUsageActive = false
    @State private var automaticallySubmittedSettlement = false

    private enum WaterAction {
        case endAndSettle, createAutomatically, retryOrder
    }

    private enum WaterEndState {
        case unconfirmed, accepted, ended, expired
    }

    @State private var waterSettlementNumber: String?
    @State private var waterOrder: ShowerSettlement?
    @State private var waterMessage: LocalizedStringKey?
    @State private var unlockMessage: LocalizedStringKey?
    @State private var issue: LocalizedStringKey?

    private var needsWaterPolling: Bool {
        unlockConfirmed && session?.credential != nil && waterAction == nil
            && waterSettlementNumber == nil && waterOrder?.orderID == nil && waterEndState != .expired
    }

    private var canProcessWater: Bool {
        #if os(iOS)
        scenePhase == .active || waterBackground.granted
        #else
        scenePhase == .active
        #endif
    }

    private var shouldPollWaterUsage: Bool { needsWaterPolling && canProcessWater }

    #if os(iOS)
    @State private var waterBackground = WaterBackgroundTime()

    private var needsBackgroundTime: Bool {
        scenePhase != .active && (needsWaterPolling || waterAction != nil)
    }
    #endif

    private struct ScanRequest: Identifiable {
        enum Source {
            case text(String)
            case pangguai(LaundryQRCode)
            #if os(macOS)
            case file(URL)
            #else
            case photo(PhotosPickerItem)
            #endif
        }
        let id = UUID()
        let source: Source
    }

    init(session: LaundrySession, initialCode: LaundryQRCode? = nil,
         onWasherResolved: (() -> Void)? = nil, onUJing: ((String) -> Void)? = nil) {
        self.onWasherResolved = onWasherResolved
        if let initialCode {
            opensCamera = false
            _request = State(initialValue: ScanRequest(source: .pangguai(initialCode)))
        }
        self.onUJing = onUJing
        self.session = session
        resolve = session.scanDevice
        isExample = false
    }

    init(example: LaundryScanDevice) {
        onUJing = nil
        session = nil
        resolve = nil
        isExample = true
        _device = State(initialValue: example)
    }

    private func startSimulatedWasher() {
        let end = Date.now.addingTimeInterval(15 * 60)
        simulatedEnd = end
        simulatedActivityUnavailable = false
        guard FiveEggsRuntime.shared.setReviewWasherEnd(end) else { return }
        #if os(iOS)
        Task {
            do {
                try await LaundryLiveActivities.startReviewDemo(until: end)
            } catch {
                guard simulatedEnd == end, !simulatedSettlement else { return }
                simulatedActivityUnavailable = true
            }
        }
        #endif
    }

    private func resetSimulatedWasher() {
        simulatedActivityUnavailable = false
        guard isExample, device?.isWasher == true,
              FiveEggsRuntime.shared.setReviewWasherEnd(nil) else { return }
        #if os(iOS)
        Task { await LaundryLiveActivities.stopReviewDemo() }
        #endif
    }

    private var scanList: some View {
        FiveEggsGroupedPage {
            if !isExample { scanActions }
            if request != nil {
                Section {
                    ProgressView("正在识别并查询设备")
                        .frame(maxWidth: .infinity)
                }
            }
            if let issue {
                Section {
                    Label(issue, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                }
            }
            #if os(iOS)
            if let dispenser, let session { Life798Section(session: session, device: dispenser) }
            #endif
            if let device { deviceSections(device) }
        }
        .navigationTitle("扫码用机")
        .onAppear { AppDebug.log("screen.open 扫码用机") }
        .fiveEggsInlineTitle()
        #if os(macOS)
        .task {
            await AppDebug.waitForVerification()
            showsPaste = AppDebug.enabled
        }
        .fileImporter(isPresented: $showsImageImporter, allowedContentTypes: [.image]) { result in
            switch result {
            case .success(let url): begin(.file(url))
            case .failure: issue = "无法打开这张图片。"
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !isExample, !scanBusy, let url = urls.first, urls.count == 1, url.isFileURL,
                  UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true else { return false }
            begin(.file(url))
            return true
        } isTargeted: { isReceivingImage = $0 }
        #endif
        .task(id: request?.id) {
            if let request { await inspect(request) }
        }
        .task(id: unlockTaskID) {
            if let unlockTaskID { await unlockWaterDevice(taskID: unlockTaskID) }
        }
        .task(id: waterAction) {
            if let waterAction { await createWaterOrder(action: waterAction) }
        }
        #if os(iOS)
        .onChange(of: needsBackgroundTime, initial: true) { waterBackground.update(needed: needsBackgroundTime) }
        .onDisappear { waterBackground.end() }
        #endif
        // Restart immediately when returning from background polling.
        .task(id: shouldPollWaterUsage ? scenePhase == .active : nil) {
            if shouldPollWaterUsage { await pollWaterUsage() }
        }
        .onChange(of: session?.credential?.firstVerifiedAt) {
            unlockTaskID = nil
            clearUnlock()
        }
    }

    var body: some View {
        scanList
        .task(id: createsWasherOrder) {
            if createsWasherOrder { await createWasherOrder() }
        }
    }

    @ViewBuilder private var scanActions: some View {
        #if os(macOS)
        Section {
            VStack(spacing: 12) {
                Image(systemName: "qrcode.viewfinder")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("拖入设备二维码图片").font(.headline)
                HStack {
                    Button("选取图片…", systemImage: "folder") { showsImageImporter = true }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut("o", modifiers: .command)
                    if showsPaste {
                        LaundryPasteButton { begin(.text($0)) }.buttonStyle(.bordered)
                    }
                }
            }
            .padding(22)
            .frame(maxWidth: .infinity)
            .background(.tint.opacity(isReceivingImage ? 0.14 : 0.05), in: RoundedRectangle(cornerRadius: 12))
        }
        .listRowBackground(Color.clear)
        .disabled(scanBusy)
        #else
        LaundryScanActions(opensCamera: opensCamera, onText: { begin(.text($0)) }, onPhoto: { begin(.photo($0)) })
            .disabled(scanBusy)
        #endif
    }

    private var scanBusy: Bool {
        checkingWater || request != nil || unlockTaskID != nil || waterAction != nil || createsWasherOrder
    }

    @ViewBuilder
    private func deviceSections(_ device: LaundryScanDevice) -> some View {
        let checkout = device.goodsID.flatMap { session?.washerCheckout(for: $0) }
        Section {
            LaundryDeviceHeader(symbol: device.symbolName, title: deviceText(device.name),
                                location: device.location.flatMap { $0.isEmpty ? nil : deviceText($0) })
        }
        if isExample || !(device.isShower || device.isDrinkingWater) || device.modes.count > 1 {
            Section(device.modeTitle) {
                if device.modes.isEmpty {
                    Text("这台设备暂未返回可选模式。").foregroundStyle(.secondary)
                }
                ForEach(device.modes) { mode in
                    if device.isWaterDevice || device.isWasher || isExample {
                        Button {
                            selectedMode = mode.id
                            resetSimulatedWasher()
                            simulatedEnd = nil
                            simulatedSettlement = false
                        } label: {
                            modeRow(mode, selectable: true)
                        }
                        .buttonStyle(.plain)
                        .disabled(unlockTaskID != nil || unlockAttempted || createsWasherOrder || (device.isWasher && checkout != nil))
                        .accessibilityInputLabels([Text(verbatim: mode.name)])
                        .accessibilityAddTraits(selectedMode == mode.id ? .isSelected : [])
                    } else {
                        modeRow(mode, selectable: false)
                    }
                }
            }
        }
        if isExample || device.isWaterDevice || device.isWasher {
            Section("支付方式") {
                if isExample { LaundryCardPaymentRow.cardLabel }
                else { LaundryCardPaymentRow().id(device.goodsID) }
            }
        }
        if device.isWaterDevice, let session {
            let settlementTitle: LocalizedStringKey = device.isShower ? "热水结算" : "直饮水结算"
            Section(device.isShower ? "热水设备" : "直饮水设备") {
                if session.credential == nil {
                    Text("请返回物联网设备账户页面重新登录。")
                } else if unlockTaskID != nil && pendingWater == nil {
                    ProgressView("正在确认设备解锁")
                        .frame(maxWidth: .infinity)
                } else if waterEndState == .ended || waterEndState == .expired {
                    Label("本次用水已结束", systemImage: "checkmark.circle")
                } else if waterEndState == .accepted {
                    Label("已发送结束指令", systemImage: "checkmark.circle")
                } else if waterEndState == .unconfirmed {
                    Label("待确认结束结果", systemImage: "clock")
                } else if waterUsageActive {
                    Label("正在用水", systemImage: "drop")
                } else if unlockConfirmed {
                    Label("已解锁，请在设备上按出水", systemImage: "lock.open")
                        .foregroundStyle(.teal)
                } else if recoveredWaterOrder != nil {
                    Text("请核对上次结算订单。")
                } else if let pendingWater {
                    if unlockTaskID != nil {
                        ProgressView("正在确认设备解锁")
                    } else {
                        DeviceAttemptWarning(record: pendingWater) {
                            guard !checkingWater, waterAction == nil, unlockTaskID == nil,
                                  let mode = pendingWater.mode, self.pendingWater == pendingWater else {
                                throw DeviceAttempt.Failure.changed
                            }
                            try waterSlot(device, session: session, mode: mode).releaseAfterReview(pendingWater)
                            clearUnlock()
                        }
                    }
                    Button("查询设备状态") {
                        unlockTaskID = nil
                        Task {
                            do { try await reviewWater(device, record: pendingWater) }
                            catch { unlockMessage = "暂时无法核实设备状态，请稍后再查。" }
                        }
                    }.disabled(checkingWater)
                    if device.remoteEndGoodsID != nil {
                        TwoTapConfirmationButton("结束用水并结算", confirmation: "再次点击结束并结算") {
                            guard !checkingWater, waterAction == nil else { return }
                            unlockTaskID = nil
                            waterAction = .endAndSettle
                        }.disabled(checkingWater || waterAction != nil)
                    }
                    if unlockReceipt != nil {
                        Button("再查解锁结果") { unlockTaskID = UUID() }.disabled(checkingWater || unlockTaskID != nil)
                    }
                } else if device.modes.isEmpty {
                    Text("设备未返回可用的用水配置，请重新扫码。")
                        .foregroundStyle(.secondary)
                } else if !unlockAttempted {
                    TwoTapConfirmationButton("解锁设备", confirmation: "再次点击确认解锁") { unlockTaskID = UUID() }
                    .id(selectedMode)
                    .disabled(selectedMode == nil)
                }
                if let unlockMessage {
                    Text(unlockMessage).foregroundStyle(.secondary)
                }
            }
            if let orderID = waterOrder?.orderID ?? recoveredWaterOrder {
                ShowerSettlementView(session: session, orderID: orderID,
                                     initialStatus: waterOrder?.orderStatus, title: settlementTitle, showsPaymentMethod: false) {
                    guard let record = pendingWater, let mode = record.mode,
                          let slot = try? waterSlot(device, session: session, mode: mode),
                          let latest = try? slot.read(), latest.id == record.id, latest.order == orderID else { return }
                    try? slot.resolve(latest)
                }
                .id(orderID)
            } else if unlockConfirmed || (pendingWater != nil && waterEndState != nil) {
                Section {
                    if waterAction == nil, device.remoteEndGoodsID != nil, waterEndState == nil {
                        TwoTapConfirmationButton("结束用水并结算", confirmation: "再次点击结束并结算",
                                                 message: "设备确认结束后，按实际用量结算。") { waterAction = .endAndSettle }
                            .disabled(session.credential == nil)
                    }
                    if let waterAction {
                        if waterAction == .endAndSettle, waterSettlementNumber == nil {
                            ProgressView(waterEndState == .accepted ? "正在查询设备服务" : "正在发送结束指令")
                        } else {
                            ProgressView("正在生成结算订单")
                        }
                    } else if waterSettlementNumber != nil {
                        Button("确认生成结算订单") { waterAction = .retryOrder }
                            .disabled(session.credential == nil)
                    }
                    if let waterMessage {
                        Text(waterMessage).foregroundStyle(.secondary)
                    }
                } header: {
                    Text(settlementTitle)
                } footer: {
                    if waterEndState == nil {
                        Text("在设备上按「结算」后，App 会自动查询。")
                    } else if waterEndState != .expired, waterSettlementNumber == nil {
                        Text("App 会自动查询结算状态。")
                    }
                }
            }
        } else if !isExample, device.isWasher, let session, device.goodsID != nil {
            if case .created(let orderID, let status) = checkout {
                ShowerSettlementView(session: session, orderID: orderID, initialStatus: status,
                                     title: "洗衣付款", isWasherOrder: true, showsPaymentMethod: false)
                    .id(orderID)
            } else {
                Section("洗衣付款") {
                    if createsWasherOrder {
                        ProgressView("正在创建洗衣订单")
                            .frame(maxWidth: .infinity)
                    } else if case .awaitingOrder(let record) = checkout, let goods = device.goodsID {
                        DeviceAttemptWarning(record: record) { try session.reviewWasher(record, goodsID: goods) }
                        Text("请先在订单记录确认本次下单结果。")
                            .foregroundStyle(.secondary)
                    } else {
                        Button("创建洗衣订单") { createsWasherOrder = true }
                            .disabled(selectedMode == nil || session.credential == nil)
                    }
                    if let washerOrderIssue {
                        Text(washerOrderIssue).foregroundStyle(.secondary)
                    }
                }
            }
        } else {
            if isExample {
                Section {
                    if simulatedSettlement {
                        Label("模拟结算完成", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.teal)
                        if let mode = device.modes.first(where: { $0.id == selectedMode }) {
                            LabeledContent("示例金额", value: "¥" + mode.price)
                        }
                        Button("再演示一次") {
                            simulatedSettlement = false
                            simulatedEnd = nil
                        }
                    } else if let simulatedEnd {
                        Label("已模拟启动", systemImage: "washer").foregroundStyle(.teal)
                        LabeledContent("剩余时间") {
                            Text(timerInterval: min(Date.now, simulatedEnd)...simulatedEnd, countsDown: true)
                                .monospacedDigit()
                        }
                        if simulatedActivityUnavailable {
                            Text("无法启动实时活动，请检查系统设置。")
                                .foregroundStyle(.secondary)
                        }
                        Button("模拟结束并结算") {
                            if let mode = device.modes.first(where: { $0.id == selectedMode }) {
                                review?.orders.insert(.init(device: device.name, mode: mode.name,
                                                            price: mode.price, date: .now), at: 0)
                            }
                            simulatedSettlement = true
                            resetSimulatedWasher()
                        }
                    } else if !device.isWasher {
                        TwoTapConfirmationButton("模拟解锁设备", confirmation: "再次点击确认解锁") {
                            simulatedEnd = .now.addingTimeInterval(60)
                        }
                        .id(selectedMode)
                        .disabled(selectedMode == nil)
                    } else {
                        TwoTapConfirmationButton("确认模拟用机", confirmation: "再次点击模拟启动", action: startSimulatedWasher)
                            .id(selectedMode)
                            .disabled(selectedMode == nil)
                    }
                } footer: {
                    Text("预览使用示例设备，不会下单或扣款。")
                }
            } else {
                Section {
                    if let officialDeviceURL {
                        Link(destination: officialDeviceURL) {
                            Label("前往设备服务网页", systemImage: "arrow.up.right.square")
                        }
                    } else {
                        Text("请在设备服务网页完成付款和启动。")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func createWasherOrder() async {
        defer { createsWasherOrder = false }
        guard !Task.isCancelled, let session, let device, device.isWasher, let goodsID = device.goodsID,
              let selectedMode, device.modes.contains(where: { $0.id == selectedMode }) else { return }
        washerOrderIssue = nil
        LaundryDiagnostics.record("washer order requested")
        do {
            try await session.createWasherCheckout(goodsID: goodsID, skuID: selectedMode)
            LaundryDiagnostics.record("washer order request finished")
        } catch {
            guard !Task.isCancelled else { return }
            LaundryDiagnostics.failure("washer order", error)
            washerOrderIssue = "暂未确认下单结果，请先查看订单记录。"
        }
    }

    private func modeRow(_ mode: LaundryScanDevice.Mode, selectable: Bool) -> some View {
        LaundryModeRow(name: deviceText(mode.name), detail: mode.feature.flatMap {
            $0.isEmpty || $0 == mode.name ? nil : deviceText($0)
        }, price: "¥" + mode.price, selected: selectable ? selectedMode == mode.id : nil)
    }

    // Localize only bundled examples. Device names from the service are also used for classification.
    private func deviceText(_ value: String) -> Text {
        isExample ? Text(LocalizedStringKey(value)) : Text(verbatim: value)
    }

    private func waterSlot(_ device: LaundryScanDevice, session: LaundrySession, mode: String) throws -> DeviceAttempt {
        try session.attempt(device.isShower ? .shower : .drinking, resource: device.goodsID ?? mode)
    }

    private func reviewWater(_ device: LaundryScanDevice, record: DeviceAttempt.Record) async throws {
        guard !checkingWater, waterAction == nil, unlockTaskID == nil, let session,
              let mode = record.mode, pendingWater?.id == record.id else {
            throw DeviceAttempt.Failure.changed
        }
        checkingWater = true
        defer { checkingWater = false }
        let slot = try waterSlot(device, session: session, mode: mode)
        let usage = try await session.authorized { try await ShowerUnlockService().waterUsage(skuID: mode, credential: $0) }
        try Task.checkCancellation()
        guard pendingWater?.id == record.id, try slot.read()?.id == record.id else { throw DeviceAttempt.Failure.changed }
        if usage.isActive || usage.settlementNumber != nil {
            if let number = usage.settlementNumber,
               let previous = try session.attempt(.settlement, resource: number).read(),
               let order = previous.order {
                try slot.attach(order, to: record, status: previous.status)
                recoveredWaterOrder = order
                return
            }
            unlockConfirmed = true
            unlockMessage = nil
            updateWaterUsage(usage, manual: false)
            if let number = usage.settlementNumber {
                waterSettlementNumber = number
                waterMessage = "请核对本人订单后再结算。"
            }
        } else { unlockMessage = "未检测到正在用水，请核对现场和订单。" }
    }

    private func unlockWaterDevice(taskID: UUID) async {
        defer {
            if unlockTaskID == taskID { unlockTaskID = nil }
        }
        guard !Task.isCancelled, let session, let account = session.credential,
              let device, device.isWaterDevice, let selectedMode else { return }
        unlockMessage = nil
        let service = ShowerUnlockService()
        LaundryDiagnostics.record("unlock: shower=\(device.isShower), checking existing request=\(unlockReceipt != nil)")
        do {
            try await session.authorized { credential in
                let receipt: ShowerUnlockReceipt
                if let unlockReceipt {
                    receipt = unlockReceipt
                } else {
                    guard !unlockAttempted else { return }
                    let slot = try waterSlot(device, session: session, mode: selectedMode)
                    if let previous = try slot.read() {
                        pendingWater = previous
                        recoveredWaterOrder = previous.order
                        unlockAttempted = true
                        self.selectedMode = previous.mode
                        return
                    }
                    let record = try slot.begin(mode: selectedMode)
                    defer { slot.finishRequest(record) }
                    pendingWater = record
                    unlockAttempted = true
                    do {
                        if device.isShower {
                            receipt = try await service.unlock(skuID: selectedMode, credential: credential)
                        } else {
                            receipt = try await service.unlockDrinkingWater(skuID: selectedMode, credential: credential)
                        }
                    } catch {
                        if let failure = error as? WUSTFailure, failure.recovery != .checkResult,
                           [.denied, .input, .busy].contains(failure.code) {
                            try slot.resolve(record)
                            if pendingWater?.id == record.id { clearUnlock() }
                        }
                        throw error
                    }
                    guard unlockTaskID == taskID else { return }
                    unlockReceipt = receipt
                    LaundryDiagnostics.record("unlock request accepted")
                }

                let confirmed = try await service.waitForUnlock(receipt, credential: credential)
                try Task.checkCancellation()
                guard unlockTaskID == taskID,
                      session.credential?.firstVerifiedAt == account.firstVerifiedAt,
                      session.credential?.userID == account.userID else { return }
                unlockConfirmed = confirmed
                LaundryDiagnostics.record("unlock confirmed=\(confirmed)")
                if !confirmed {
                    unlockMessage = "设备暂未确认解锁，可再次查询结果。"
                }
            }
        } catch {
            guard !Task.isCancelled else { return }
            LaundryDiagnostics.failure("unlock", error)
            if error is LaundryAuthError, session.credential == nil {
                unlockMessage = "物联网设备账户登录已失效。"
            } else if unlockReceipt != nil {
                unlockMessage = "暂时无法查询解锁结果，可稍后再查。"
            } else {
                unlockMessage = "未能确认解锁请求，请先查看设备状态。"
            }
        }
    }

    private func pollWaterUsage() async {
        guard let session, let account = session.credential, let selectedMode else { return }
        let service = ShowerUnlockService()
        let interval = device?.isDrinkingWater == true ? WaterUsagePolling.drinkingWater : WaterUsagePolling.shower
        await WaterUsagePolling.run(every: interval) {
            guard shouldPollWaterUsage else { return false }
            do {
                let usage = try await session.authorized { credential in
                    try await service.waterUsage(skuID: selectedMode, credential: credential)
                }
                try Task.checkCancellation()
                guard shouldPollWaterUsage, self.selectedMode == selectedMode,
                      session.credential?.firstVerifiedAt == account.firstVerifiedAt,
                      session.credential?.userID == account.userID else { return false }
                if usage.isActive != waterUsageActive || usage.settlementNumber != nil
                    || (usage.isEnded && waterEndState != .ended) || usage.statusCode == 6 {
                    LaundryDiagnostics.record("automatic water usage: status=\(usage.statusCode), settlement available=\(usage.settlementNumber != nil)")
                }
                updateWaterUsage(usage, manual: false)
                if let number = usage.settlementNumber {
                    waterSettlementNumber = number
                    waterAction = .createAutomatically
                    return false
                }
            } catch {
                guard !Task.isCancelled, shouldPollWaterUsage,
                      session.credential?.firstVerifiedAt == account.firstVerifiedAt,
                      session.credential?.userID == account.userID else { return false }
                LaundryDiagnostics.failure("automatic water usage", error)
            }
            return shouldPollWaterUsage
        }
    }

    private func updateWaterUsage(_ usage: DrinkingWaterUsage, manual: Bool) {
        waterUsageActive = usage.isActive
        if (usage.statusCode == 6 || usage.isEnded), usage.settlementNumber == nil,
           let record = pendingWater, let session, let device, let mode = record.mode,
           let slot = try? waterSlot(device, session: session, mode: mode) {
            try? slot.resolve(record)
            pendingWater = nil
        }
        if usage.statusCode == 6 {
            waterEndState = .expired
            waterMessage = "本次用水会话已超时，可查看设备订单。"
        } else if usage.isEnded {
            waterEndState = .ended
            waterMessage = usage.settlementNumber == nil ? "本次暂无可结算的用水记录。" : nil
        } else if manual {
            if usage.isActive {
                waterMessage = "设备尚未确认用水结束。"
            } else if waterEndState != nil {
                waterMessage = "暂未查到本次结算记录，App 会继续查询。"
            } else {
                waterMessage = "设备未返回可结算的用水状态，请在设备上确认。"
            }
        }
    }

    private func createWaterOrder(action: WaterAction) async {
        defer { if !Task.isCancelled { waterAction = nil } }
        guard !Task.isCancelled, let session, let account = session.credential,
              let device, device.isWaterDevice, unlockConfirmed || (pendingWater != nil && action == .endAndSettle), waterOrder?.orderID == nil,
              let selectedMode else { return }
        if action == .createAutomatically {
            guard !automaticallySubmittedSettlement else { return }
            guard canProcessWater else {
                // Background time expired before submission. Query again on return.
                waterSettlementNumber = nil
                return
            }
            automaticallySubmittedSettlement = true
        }
        waterMessage = nil
        LaundryDiagnostics.record("water settlement: shower=\(device.isShower), remote end requested=\(action == .endAndSettle)")
        var step = "water usage"
        do {
            try await session.authorized { credential in
                let service = ShowerUnlockService()
                if action == .endAndSettle, waterEndState == nil, let goodsID = device.remoteEndGoodsID {
                    let wasConfirmed = unlockConfirmed
                    unlockConfirmed = true
                    waterEndState = .unconfirmed
                    step = "remote water end"
                    LaundryDiagnostics.record("remote water end sending")
                    let accepted = if device.isShower {
                        try await service.endShower(goodsID: goodsID, credential: credential)
                    } else {
                        try await service.endDrinkingWater(goodsID: goodsID, credential: credential)
                    }
                    try Task.checkCancellation()
                    guard session.credential?.firstVerifiedAt == account.firstVerifiedAt,
                          session.credential?.userID == account.userID else { return }
                    guard accepted else {
                        waterEndState = nil
                        if !wasConfirmed { unlockConfirmed = false }
                        LaundryDiagnostics.record("remote water end declined")
                        waterMessage = "设备未接受结束指令，可在机器上按「结算」。"
                        return
                    }
                    waterEndState = .accepted
                    LaundryDiagnostics.record("remote water end accepted")
                }

                let number: String
                if let waterSettlementNumber {
                    number = waterSettlementNumber
                } else {
                    step = "water usage"
                    let usage = try await service.waterUsage(skuID: selectedMode, credential: credential)
                    LaundryDiagnostics.record("water usage: status=\(usage.statusCode), active=\(usage.isActive), ended=\(usage.isEnded), settlement available=\(usage.settlementNumber != nil)")
                    try Task.checkCancellation()
                    guard session.credential?.firstVerifiedAt == account.firstVerifiedAt,
                          session.credential?.userID == account.userID else { return }
                    updateWaterUsage(usage, manual: true)
                    guard let settlementNumber = usage.settlementNumber else { return }
                    number = settlementNumber
                    waterSettlementNumber = settlementNumber
                }
                step = "water order creation"
                let settlement = try session.attempt(.settlement, resource: number)
                if let previous = try settlement.read() {
                    if let id = previous.order, let pendingWater {
                        try waterSlot(device, session: session, mode: selectedMode).attach(id, to: pendingWater, status: previous.status)
                    }
                    recoveredWaterOrder = previous.order
                    waterMessage = previous.order == nil ? "结算结果尚未确认，请查看本人订单，勿重复提交。" : nil
                    return
                }
                let submission = try settlement.begin()
                defer { settlement.finishRequest(submission) }
                LaundryDiagnostics.record("water order requested")
                let result: ShowerSettlement
                do {
                    result = try await ShowerPaymentService().createSettlement(preOrderNo: number, credential: credential)
                } catch {
                    if let failure = error as? WUSTFailure, failure.recovery != .checkResult,
                       [.denied, .input].contains(failure.code) { try? settlement.resolve(submission) }
                    throw error
                }
                if let id = result.orderID { try settlement.attach(id, to: submission, status: result.orderStatus) }
                try Task.checkCancellation()
                guard session.credential?.firstVerifiedAt == account.firstVerifiedAt,
                      session.credential?.userID == account.userID else { return }
                waterOrder = result
                if let id = result.orderID, let record = pendingWater {
                    let slot = try waterSlot(device, session: session, mode: selectedMode)
                    try slot.attach(id, to: record, status: result.orderStatus)
                }
                LaundryDiagnostics.record("water order: created=\(result.orderID != nil), status=\(result.orderStatus ?? -1)")
                if result.orderID == nil { waterMessage = "结算结果尚未确认，请查看本人订单，勿重复提交。" }
            }
        } catch {
            guard !Task.isCancelled, session.credential?.firstVerifiedAt == account.firstVerifiedAt,
                  session.credential?.userID == account.userID else { return }
            LaundryDiagnostics.failure(step, error)
            switch step {
            case "remote water end":
                waterMessage = "暂未确认结束指令是否送达，可在设备上确认。"
            case "water order creation":
                waterMessage = "结算结果尚未确认，请查看本人订单，勿重复提交。"
            default:
                waterMessage = "暂时无法查询设备用水状态，App 会自动重试。"
            }
        }
    }

    private func clearUnlock() {
        waterSettlementNumber = nil
        waterOrder = nil
        waterAction = nil
        waterEndState = nil
        waterUsageActive = false
        automaticallySubmittedSettlement = false
        waterMessage = nil
        unlockReceipt = nil
        unlockAttempted = false
        pendingWater = nil
        recoveredWaterOrder = nil
        unlockConfirmed = false
        unlockMessage = nil
    }

    private func begin(_ source: ScanRequest.Source) {
        guard unlockTaskID == nil, waterAction == nil, !createsWasherOrder else { return }
        clearUnlock()
        issue = nil
        washerOrderIssue = nil
        officialDeviceURL = nil
        device = nil
        selectedMode = nil
        #if os(iOS)
        dispenser = nil
        #endif
        request = ScanRequest(source: source)
    }

    private func inspect(_ input: ScanRequest) async {
        defer {
            if request?.id == input.id { request = nil }
        }
        guard let resolve else { return }
        var step = "device QR recognition"
        LaundryDiagnostics.record("device QR recognition started")
        do {
            let code: LaundryQRCode
            switch input.source {
            case .pangguai(let value): code = value
            case .text(let text):
                #if os(iOS)
                if let water = UtilityDevice(text) { dispenser = water; return }
                if let onUJing, let link = try? SmartLaundryDiscovery.washerQRCode(from: [text]) {
                    onUJing(link)
                    return
                }
                #endif
                code = try LaundryQRCode(scannedText: text)
            #if os(macOS)
            case .file(let url):
                code = try await Task.detached { try Self.readCode(from: url) }.value
            #else
            case .photo(let photo):
                guard let data = try await photo.loadTransferable(type: Data.self) else {
                    throw LaundryDeviceStartError.invalidImage
                }
                try Task.checkCancellation()
                #if os(iOS)
                let recognized = try await LaundryDeviceCode.read(data)
                guard request?.id == input.id, !Task.isCancelled else { return }
                switch recognized {
                case .life798(let water): dispenser = water; return
                case .ujing(let link):
                    guard let onUJing else { throw LaundryDeviceStartError.invalidQRCode }
                    onUJing(link)
                    return
                case .pangguai(let value): code = value
                }
                #else
                code = try await Task.detached { try LaundryQRCodeReader().read(imageData: data) }.value
                #endif
            #endif
            }
            try Task.checkCancellation()
            step = "device lookup"
            LaundryDiagnostics.record("device QR recognized, querying device")
            let found = try await resolve(code)
            guard request?.id == input.id, !Task.isCancelled else { return }
            var officialURL = URLComponents()
            officialURL.scheme = "https"
            officialURL.host = "h5.qiekj.com"
            officialURL.path = "/skip"
            officialURL.queryItems = [URLQueryItem(name: code.kind.rawValue, value: code.value)]
            officialURL.percentEncodedQuery = officialURL.percentEncodedQuery?
                .replacingOccurrences(of: "+", with: "%2B")
            officialDeviceURL = officialURL.url
            if found.isWaterDevice, let session {
                for mode in found.modes {
                    let slot = try waterSlot(found, session: session, mode: mode.id)
                    if let record = try slot.read() {
                        pendingWater = record
                        unlockAttempted = true
                        selectedMode = record.mode
                        recoveredWaterOrder = record.order
                        break
                    }
                    if found.goodsID != nil { break }
                }
            }
            device = found
            if found.isWasher { onWasherResolved?() }
            LaundryDiagnostics.record("device resolved: washer=\(found.isWasher), shower=\(found.isShower), drinking water=\(found.isDrinkingWater), remote end=\(found.remoteEndGoodsID != nil), modes=\(found.modes.count)")
            if pendingWater == nil, found.isWaterDevice || found.isWasher, found.modes.count == 1 { selectedMode = found.modes.first?.id }
        } catch {
            guard request?.id == input.id, !Task.isCancelled, !(error is CancellationError) else { return }
            LaundryDiagnostics.failure(step, error)
            switch error {
            case let failure as WUSTFailure:
                issue = LocalizedStringKey(failure.localizedDescription)
            case LaundryAuthError.loginRequired:
                issue = "物联网设备账户登录已失效，请返回洗衣页重新登录。"
            case LaundryDeviceStartError.invalidQRCode, LaundryDeviceStartError.qrCodeNotFound:
                issue = "没有识别到物联网设备二维码，请换一张图或重扫。"
            case LaundryDeviceStartError.ambiguousQRCodes:
                issue = "照片中有多个设备码，请只保留目标机器的二维码。"
            case LaundryDeviceStartError.invalidImage:
                issue = "无法读取这张图片，请换一张清晰的照片。"
            default:
                issue = "设备查询失败，请检查网络后重新扫码。"
            }
        }
    }

    #if os(macOS)
    private nonisolated static func readCode(from url: URL) throws -> LaundryQRCode {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        let data: Data
        do {
            let file = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard file.isRegularFile == true, let size = file.fileSize, (1...20_000_000).contains(size) else {
                throw LaundryDeviceStartError.invalidImage
            }
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw LaundryDeviceStartError.invalidImage
        }
        return try LaundryQRCodeReader().read(imageData: data)
    }
    #endif

}

struct LaundryDeviceHeader: View {
    let symbol: String
    let title: Text
    let location: Text?

    var body: some View {
        HStack(spacing: 15) {
            Image(systemName: symbol)
                .font(.title2.weight(.medium))
                .foregroundStyle(.teal)
                .frame(width: 48, height: 48)
                .background(.teal.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                title.font(.headline)
                if let location { location.font(.subheadline).foregroundStyle(.secondary) }
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

struct LaundryModeRow: View {
    let name: Text
    let detail: Text?
    let price: String
    let selected: Bool?

    var body: some View {
        HStack {
            if let selected {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                name
                if let detail { detail.font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Text(price).monospacedDigit()
        }
        .foregroundStyle(.primary)
        .contentShape(Rectangle())
    }
}

private struct LaundryPasteButton: View {
    let onText: (String) -> Void
    @State private var isPresented = false
    @State private var pastedText = ""

    var body: some View {
        Button { isPresented = true } label: {
            #if os(macOS)
            Label("粘贴二维码文本", systemImage: "doc.on.clipboard")
            #else
            Label("粘贴二维码内容", systemImage: "doc.on.clipboard").foregroundStyle(.tint)
            #endif
        }
        .alert("粘贴设备二维码", isPresented: $isPresented) {
            TextField("二维码完整内容", text: $pastedText)
            Button("查询") {
                onText(pastedText)
                pastedText = ""
            }
            .disabled(pastedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("取消", role: .cancel) { pastedText = "" }
        }
    }
}

#if !os(macOS)
struct LaundryScanActions: View {
    var opensCamera = true
    let onText: (String) -> Void
    let onPhoto: (PhotosPickerItem) -> Void
    @State private var showsPaste = AppDebug.enabled
    @State private var photo: PhotosPickerItem?
    #if os(iOS)
    @State private var showsCamera = false
    @State private var showsPhotos = false
    @State private var openPhotosAfterCamera = false
    @State private var attemptedCamera = false
    @State private var issue: LocalizedStringKey?
    #endif

    var body: some View {
        Section {
            #if os(iOS)
            cameraButton
            #endif
            PhotosPicker(selection: $photo, matching: .images) {
                Label("从相册识别", systemImage: "photo.on.rectangle").foregroundStyle(.tint)
            }
            .onChange(of: photo) { _, next in
                guard let next else { return }
                photo = nil
                onPhoto(next)
            }
            .task {
                await AppDebug.waitForVerification()
                showsPaste = AppDebug.enabled
            }
            if showsPaste { LaundryPasteButton(onText: onText) }
        }
    }

    #if os(iOS)
    private var cameraButton: some View {
        Button {
            Task { await openCamera() }
        } label: {
            Label("打开相机", systemImage: "qrcode.viewfinder").foregroundStyle(.tint)
        }
        .task {
            guard opensCamera, !attemptedCamera else { return }
            attemptedCamera = true
            await openCamera()
        }
        .photosPicker(isPresented: $showsPhotos, selection: $photo, matching: .images)
        .sheet(isPresented: $showsCamera, onDismiss: {
            if openPhotosAfterCamera {
                openPhotosAfterCamera = false
                showsPhotos = true
            }
        }) {
            LaundryCameraSheet(close: { showsCamera = false }, choosePhoto: {
                openPhotosAfterCamera = true
                showsCamera = false
            }) { result in
                guard showsCamera else { return }
                showsCamera = false
                switch result {
                case .success(let text): onText(text)
                case .failure: issue = "相机暂不可用，请从相册选图。"
                }
            }
        }
        .alert("相机不可用", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("好", role: .cancel) { issue = nil }
        } message: {
            if let issue { Text(issue) }
        }
    }

    private func openCamera() async {
        guard DataScannerViewController.isSupported else {
            issue = "此设备无法实时扫码，请从相册选图。"
            return
        }
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            issue = "未获得相机权限，可在系统设置打开，或从相册识别。"
            return
        }
        guard DataScannerViewController.isAvailable else {
            issue = "相机暂不可用，请从相册选图。"
            return
        }
        guard !Task.isCancelled else { return }
        issue = nil
        showsCamera = true
    }
    #endif
}
#endif

#if os(iOS)
// Decode once and reject photos containing more than one supported device, even across services.
nonisolated enum LaundryDeviceCode: Hashable, Sendable {
    case pangguai(LaundryQRCode)
    case ujing(String)
    case life798(UtilityDevice)

    static func select(_ candidates: [String]) throws -> Self {
        var codes = Set<Self>()
        for text in candidates {
            if let water = UtilityDevice(text) {
                codes.insert(.life798(water))
            } else if let link = try? SmartLaundryDiscovery.washerQRCode(from: [text]) {
                codes.insert(.ujing(link))
            } else if let code = try? LaundryQRCode(scannedText: text) {
                codes.insert(.pangguai(code))
            }
        }
        guard let code = codes.first else { throw LaundryDeviceStartError.qrCodeNotFound }
        guard codes.count == 1 else { throw LaundryDeviceStartError.ambiguousQRCodes }
        return code
    }

    @concurrent static func read(_ data: Data) async throws -> Self {
        try Task.checkCancellation()
        let candidates = try LaundryQRCodeReader().payloads(imageData: data)
        try Task.checkCancellation()
        return try select(candidates)
    }
}

private struct LaundryCameraSheet: View {
    let close: () -> Void
    let choosePhoto: () -> Void
    let finish: (Result<String, Error>) -> Void

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let compact = size.height < 440
            let side = max(0, min(320, compact ? size.width - 152 : size.width * 0.74,
                                  size.height - (compact ? 88 : 240)))
            let region = CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2 - (compact ? 28 : 0),
                                width: side, height: side)
            LaundryCameraScanner(region: region, finish: finish)
            .frame(width: size.width, height: size.height)
            .overlay {
                LaundryViewfinder(region: region, compact: compact, close: close, choosePhoto: choosePhoto)
            }
        }
        .background(.black)
        .presentationBackground(.black)
        .viewportSheet()
    }
}

private struct LaundryViewfinder: View {
    let region: CGRect
    let compact: Bool
    let close: () -> Void
    let choosePhoto: () -> Void

    var body: some View {
        ZStack {
            Canvas { context, size in
                let window = Path(roundedRect: region, cornerRadius: 16)
                var mask = Path(CGRect(origin: .zero, size: size))
                mask.addPath(window)
                context.fill(mask, with: .linearGradient(
                    Gradient(colors: [.black.opacity(0.65), .black.opacity(0.36), .black.opacity(0.68)]),
                    startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)
                ), style: FillStyle(eoFill: true))

                context.translateBy(x: region.midX, y: region.midY)
                let edge = region.width / 2
                let length = min(32, edge * 0.6)
                var corner = Path()
                corner.move(to: CGPoint(x: -edge, y: -edge + length))
                corner.addArc(tangent1End: CGPoint(x: -edge, y: -edge),
                              tangent2End: CGPoint(x: -edge + length, y: -edge), radius: min(16, length))
                corner.addLine(to: CGPoint(x: -edge + length, y: -edge))
                for _ in 0..<4 {
                    context.stroke(corner, with: .color(.white),
                                   style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                    context.rotate(by: .degrees(90))
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            HStack {
                Button("取消", systemImage: "xmark", action: close)
                Spacer()
                Button("从相册识别", systemImage: "photo", action: choosePhoto)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(CameraButtonStyle())
            .padding(18)
            .frame(maxHeight: .infinity, alignment: .top)

            Text("将设备二维码放入框内")
                .font(.subheadline.weight(.medium))
                .shadow(color: .black.opacity(0.85), radius: 3, y: 1)
                .position(x: region.midX, y: region.maxY + 36)
                .allowsHitTesting(false)
        }
        .foregroundStyle(.white)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .environment(\.colorScheme, .dark)
    }

    private struct CameraButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            let icon = configuration.label
                .font(.system(size: 18, weight: .medium))
                .frame(width: 46, height: 46)
                .contentShape(Circle())
                .opacity(configuration.isPressed ? 0.6 : 1)
            if #available(iOS 26, macOS 26, *) {
                icon.glassEffect(.regular.interactive(), in: .circle)
            } else {
                icon.background(.thinMaterial, in: Circle())
            }
        }
    }
}

private struct LaundryCameraScanner: UIViewControllerRepresentable {
    let region: CGRect
    let finish: (Result<String, Error>) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finish: finish) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            recognizesMultipleItems: false,
            isGuidanceEnabled: false,
            isHighlightingEnabled: true
        )
        controller.regionOfInterest = region
        controller.delegate = context.coordinator
        let coordinator = context.coordinator
        Task { @MainActor in
            guard !coordinator.completed else { return }
            do { try controller.startScanning() }
            catch { coordinator.complete(.failure(error)) }
        }
        return controller
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {
        controller.regionOfInterest = region
    }

    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        coordinator.completed = true
        controller.stopScanning()
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var completed = false
        let finish: (Result<String, Error>) -> Void

        init(finish: @escaping (Result<String, Error>) -> Void) { self.finish = finish }

        func complete(_ result: Result<String, Error>) {
            guard !completed else { return }
            completed = true
            finish(result)
        }

        func dataScanner(_ dataScanner: DataScannerViewController,
                         didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            guard case .barcode(let item)? = addedItems.first, let text = item.payloadStringValue else { return }
            dataScanner.stopScanning()
            complete(.success(text))
        }

        func dataScanner(_ dataScanner: DataScannerViewController,
                         becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            complete(.failure(error))
        }
    }
}
#endif

#if DEBUG
#Preview("扫码用机 示例") {
    NavigationStack {
        LaundryScanView(example: .example)
    }
}
#endif
