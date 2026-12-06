#if os(macOS)
import UniformTypeIdentifiers
#else
import PhotosUI
#endif
import SwiftUI
import WUSTFoundation

#if os(iOS)
import AVFoundation
import Vision
import VisionKit
#endif

struct LaundryScanDevice {
    struct Mode: Identifiable {
        let id: String
        let name: String
        let feature: String?
        let price: String
    }

    let isShower: Bool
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

    var symbolName: String {
        for label in [categoryName, name, location].compactMap({ $0 }) {
            if label.contains("直饮水") || label.contains("饮水") { return "mug" }
            if label.contains("洗衣") { return "washer" }
            if label.contains("热水") || label.contains("淋浴") { return "shower" }
        }
        return "qrcode"
    }

    init(options: LaundryDeviceOptions) {
        isShower = (options.device.categoryCode ?? options.scannedDevice.categoryCode) == "08"
        remoteEndGoodsID = options.device.supportAppUserFinish == true ? options.device.goodsID : nil
        goodsID = options.device.goodsID
        name = options.device.name
        location = options.device.organizationName
        categoryName = options.scannedDevice.categoryName
        modes = options.modes.map { Mode(id: $0.id, name: $0.name, feature: $0.feature, price: $0.price) }
    }

    static let example = LaundryScanDevice(
        name: "洗衣机 08", location: "黄家湖 · 学生公寓洗衣房",
        modes: [
            .init(id: "quick", name: "标准快洗", feature: "约 25 分钟", price: "3.00"),
            .init(id: "normal", name: "标准洗", feature: "约 40 分钟", price: "4.00"),
            .init(id: "large", name: "大件洗", feature: "约 55 分钟", price: "6.00")
        ]
    )

    static let exampleDrinkingWater = LaundryScanDevice(
        name: "直饮水机 03", location: "黄家湖 · 学生公寓",
        modes: [.init(id: "water", name: "常温水", feature: "按用量结算", price: "0.30")]
    )

    static let exampleShower = LaundryScanDevice(
        name: "热水淋浴 06", location: "黄家湖 · 学生公寓",
        modes: [.init(id: "shower", name: "热水淋浴", feature: "按用量结算", price: "1.20")]
    )

    private init(name: String, location: String?, modes: [Mode]) {
        isShower = false
        remoteEndGoodsID = nil
        goodsID = nil
        self.name = name
        self.location = location
        categoryName = nil
        self.modes = modes
    }
}

struct LaundryScanView: View {
    private let resolve: ((LaundryQRCode) async throws -> LaundryScanDevice)?
    private let session: LaundrySession?
    private let isExample: Bool
    @State private var device: LaundryScanDevice?
    @State private var officialDeviceURL: URL?
    @State private var createsWasherOrder = false
    @State private var washerOrderIssue: LocalizedStringKey?
    @State private var selectedMode: String?
    #if os(macOS)
    @State private var showsImageImporter = false
    @State private var isReceivingImage = false
    #else
    @State private var photo: PhotosPickerItem?
    #endif
    @State private var request: ScanRequest?
    @State private var pastedText = ""
    @State private var showsInput = false
    @State private var showsCamera = false
    @State private var simulatedEnd: Date?
    @State private var simulatedSettlement = false
    @State private var simulatedActivityUnavailable = false
    @State private var unlockTaskID: UUID?
    @State private var unlockReceipt: ShowerUnlockReceipt?
    @State private var unlockAttempted = false
    @State private var unlockConfirmed = false
    @State private var waterEndRequested = false
    @State private var waterAction: WaterAction?

    private enum WaterAction {
        case query, endAndSettle
    }
    @State private var waterSettlementNumber: String?
    @State private var waterOrder: ShowerSettlement?
    @State private var unlockMessage: LocalizedStringKey?
    @State private var issue: LocalizedStringKey?

    private struct ScanRequest: Identifiable {
        enum Source {
            case text(String)
            #if os(macOS)
            case file(URL)
            #else
            case photo(PhotosPickerItem)
            #endif
        }
        let id = UUID()
        let source: Source
    }

    init(session: LaundrySession) {
        self.session = session
        resolve = session.scanDevice
        isExample = false
        #if os(iOS)
        _showsCamera = State(initialValue: true)
        #endif
    }

    init(example: LaundryScanDevice) {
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
        List {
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
            if let device { deviceSections(device) }
        }
        .fiveEggsGroupedList()
        .navigationTitle("扫码用机")
        .fiveEggsInlineTitle()
        #if os(macOS)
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
        #else
        .onChange(of: photo) { _, next in
            guard let next else { return }
            begin(.photo(next))
            photo = nil
        }
        #endif
        .task(id: request?.id) {
            if let request { await inspect(request) }
        }
        .alert("粘贴设备二维码", isPresented: $showsInput) {
            TextField("二维码完整内容", text: $pastedText)
            Button("查询") {
                begin(.text(pastedText))
                pastedText = ""
            }
            .disabled(pastedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("取消", role: .cancel) { pastedText = "" }
        }
        .task(id: unlockTaskID) {
            if let unlockTaskID { await unlockWaterDevice(taskID: unlockTaskID) }
        }
        .task(id: waterAction) {
            if let waterAction { await createWaterOrder(action: waterAction) }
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
        #if os(iOS)
        .sheet(isPresented: $showsCamera) {
            NavigationStack {
                GeometryReader { geometry in
                    let side = min(280, geometry.size.width * 0.74, geometry.size.height * 0.62)
                    let frame = CGRect(
                        x: (geometry.size.width - side) / 2,
                        y: (geometry.size.height - side) / 2,
                        width: side,
                        height: side
                    )
                    ZStack(alignment: .topLeading) {
                        LaundryCameraScanner(region: frame) { result in
                            showsCamera = false
                            switch result {
                            case .success(let text): begin(.text(text))
                            case .failure: issue = "相机暂不可用，请从相册选图或粘贴二维码。"
                            }
                        }

                        Path { path in
                            path.addRect(CGRect(origin: .zero, size: geometry.size))
                            path.addRoundedRect(in: frame, cornerSize: CGSize(width: 22, height: 22))
                        }
                        .fill(.black.opacity(0.48), style: FillStyle(eoFill: true))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)

                        RoundedRectangle(cornerRadius: 22)
                            .strokeBorder(.white.opacity(0.9), lineWidth: 2)
                            .frame(width: side, height: side)
                            .position(x: frame.midX, y: frame.midY)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)

                        Text("将设备二维码放入框内")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 16)
                            .padding(.top, frame.maxY + 16)
                            .allowsHitTesting(false)
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                }
                .navigationTitle("扫描设备二维码")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { showsCamera = false }
                    }
                }
            }
        }
        #endif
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
                    Button("粘贴二维码文本", systemImage: "doc.on.clipboard") { showsInput = true }
                        .buttonStyle(.bordered)
                }
            }
            .padding(22)
            .frame(maxWidth: .infinity)
            .background(.tint.opacity(isReceivingImage ? 0.14 : 0.05), in: RoundedRectangle(cornerRadius: 12))
        }
        .listRowBackground(Color.clear)
        .disabled(scanBusy)
        #else
        Section {
            #if os(iOS)
            Button {
                Task { await openCamera() }
            } label: { Label("打开相机", systemImage: "qrcode.viewfinder") }
            #endif
            PhotosPicker(selection: $photo, matching: .images) {
                Label("从相册识别", systemImage: "photo.on.rectangle")
            }
            Button { showsInput = true } label: {
                Label("粘贴二维码内容", systemImage: "doc.on.clipboard")
            }
        }
        .disabled(scanBusy)
        #endif
    }

    private var scanBusy: Bool {
        request != nil || unlockTaskID != nil || waterAction != nil || createsWasherOrder
    }

    @ViewBuilder
    private func deviceSections(_ device: LaundryScanDevice) -> some View {
        Section {
            HStack(spacing: 15) {
                Image(systemName: device.symbolName)
                    .font(.title2.weight(.medium))
                    .foregroundStyle(.teal)
                    .frame(width: 48, height: 48)
                    .background(.teal.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(device.name).font(.headline)
                    if let location = device.location, !location.isEmpty {
                        Text(location).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 6)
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
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(unlockTaskID != nil || unlockAttempted || createsWasherOrder)
                        .accessibilityAddTraits(selectedMode == mode.id ? .isSelected : [])
                    } else {
                        modeRow(mode, selectable: false)
                    }
                }
            }
        }
        if device.isWaterDevice, let session {
            Section(device.isShower ? "热水设备" : "直饮水设备") {
                if session.credential == nil {
                    Text("请返回物联网设备账户页面重新登录。")
                } else if unlockTaskID != nil {
                    ProgressView("正在确认设备解锁")
                        .frame(maxWidth: .infinity)
                } else if unlockConfirmed {
                    Label("已解锁，请在设备上按出水", systemImage: "lock.open")
                        .foregroundStyle(.teal)
                } else if unlockReceipt != nil {
                    Button("再查解锁结果") { unlockTaskID = UUID() }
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
            if device.isShower {
                Section("热水结算") {
                    NavigationLink("查看热水订单") { LaundryOrders(session: session) }
                }
            } else if let orderID = waterOrder?.orderID {
                ShowerSettlementView(session: session, orderID: orderID,
                                     initialStatus: waterOrder?.orderStatus, title: "直饮水结算")
                    .id(orderID)
            } else if unlockConfirmed {
                Section {
                    if waterAction != nil {
                        ProgressView("正在查询结算状态")
                            .frame(maxWidth: .infinity)
                    } else {
                        if device.remoteEndGoodsID != nil, !waterEndRequested, waterSettlementNumber == nil {
                            TwoTapConfirmationButton("结束用水并结算", confirmation: "再次点击结束并结算",
                                                     message: "设备确认结束后，按实际用量结算。") { waterAction = .endAndSettle }
                                .disabled(session.credential == nil)
                        }
                        Button("查询结算状态") { waterAction = .query }
                            .disabled(session.credential == nil)
                    }
                } header: {
                    Text("直饮水结算")
                } footer: {
                    Text("也可在设备上按「结算」，再回到这里查询。")
                }
            }
        } else if !isExample, device.isWasher, let session, let goodsID = device.goodsID {
            if case .created(let orderID) = session.washerCheckout(for: goodsID) {
                ShowerSettlementView(session: session, orderID: orderID, initialStatus: nil,
                                     title: "洗衣付款", isWasherOrder: true)
                    .id(orderID)
            } else {
                Section("洗衣付款") {
                    LabeledContent("支付方式", value: "校园一卡通")
                    if createsWasherOrder {
                        ProgressView("正在创建洗衣订单")
                            .frame(maxWidth: .infinity)
                    } else if session.washerCheckout(for: goodsID) != nil {
                        Text("请先在订单记录确认本次下单结果。")
                            .foregroundStyle(.secondary)
                    } else {
                        TwoTapConfirmationButton("创建洗衣订单", confirmation: "再次点击确认下单",
                                                 message: "最终金额以校园一卡通收银台为准。") { createsWasherOrder = true }
                            .id(selectedMode)
                            .disabled(selectedMode == nil || session.credential == nil)
                    }
                    if let washerOrderIssue {
                        Text(washerOrderIssue).foregroundStyle(.secondary)
                    }
                    NavigationLink("查看洗衣订单") { LaundryOrders(session: session) }
                }
            }
        } else {
            if isExample {
                Section("支付方式") {
                    Text("校园一卡通")
                }
            }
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
        do {
            try await session.createWasherCheckout(goodsID: goodsID, skuID: selectedMode)
        } catch {
            guard !Task.isCancelled else { return }
            washerOrderIssue = "暂未确认下单结果，请先查看订单记录。"
        }
    }

    private func modeRow(_ mode: LaundryScanDevice.Mode, selectable: Bool) -> some View {
        HStack {
            if selectable {
                Image(systemName: selectedMode == mode.id ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selectedMode == mode.id ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(mode.name)
                if let feature = mode.feature, !feature.isEmpty, feature != mode.name {
                    Text(feature).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text("¥\(mode.price)").monospacedDigit()
        }
        .foregroundStyle(.primary)
    }

    private func unlockWaterDevice(taskID: UUID) async {
        defer {
            if unlockTaskID == taskID { unlockTaskID = nil }
        }
        guard !Task.isCancelled, let session, let account = session.credential,
              let device, device.isWaterDevice, let selectedMode else { return }
        unlockMessage = nil
        let service = ShowerUnlockService()
        do {
            try await session.authorized { credential in
                let receipt: ShowerUnlockReceipt
                if let unlockReceipt {
                    receipt = unlockReceipt
                } else {
                    guard !unlockAttempted else { return }
                    unlockAttempted = true
                    if device.isShower {
                        receipt = try await service.unlock(skuID: selectedMode, credential: credential)
                    } else {
                        receipt = try await service.unlockDrinkingWater(skuID: selectedMode, credential: credential)
                    }
                    guard unlockTaskID == taskID else { return }
                    unlockReceipt = receipt
                }

                let confirmed = try await service.waitForUnlock(receipt, credential: credential)
                try Task.checkCancellation()
                guard unlockTaskID == taskID,
                      session.credential?.firstVerifiedAt == account.firstVerifiedAt,
                      session.credential?.userID == account.userID else { return }
                unlockConfirmed = confirmed
                if !confirmed {
                    unlockMessage = "设备暂未确认解锁，可再次查询结果。"
                }
            }
        } catch {
            guard !Task.isCancelled else { return }
            if error is LaundryAuthError, session.credential == nil {
                unlockMessage = "物联网设备账户登录已失效。"
            } else if unlockReceipt != nil {
                unlockMessage = "暂时无法查询解锁结果，可稍后再查。"
            } else {
                unlockMessage = "未能确认解锁请求，请先查看设备状态。"
            }
        }
    }

    private func createWaterOrder(action: WaterAction) async {
        defer { if !Task.isCancelled { waterAction = nil } }
        guard !Task.isCancelled, let session, let account = session.credential,
              let device, device.isDrinkingWater, unlockConfirmed, waterOrder?.orderID == nil,
              let selectedMode else { return }
        unlockMessage = nil
        do {
            try await session.authorized { credential in
                let number: String
                if let waterSettlementNumber {
                    number = waterSettlementNumber
                } else {
                    let service = ShowerUnlockService()
                    var usage = try await service.drinkingWaterUsage(skuID: selectedMode, credential: credential)
                    try Task.checkCancellation()
                    guard session.credential?.firstVerifiedAt == account.firstVerifiedAt else { return }
                    if action == .endAndSettle, usage.isActive, !waterEndRequested, let goodsID = device.remoteEndGoodsID {
                        waterEndRequested = true
                        guard try await service.endDrinkingWater(goodsID: goodsID, credential: credential) else {
                            try Task.checkCancellation()
                            waterEndRequested = false
                            unlockMessage = "设备未接受结束指令，可在机器上按「结算」。"
                            return
                        }
                        for _ in 0..<5 {
                            try await Task.sleep(for: .seconds(1))
                            guard session.credential?.firstVerifiedAt == account.firstVerifiedAt,
                                  session.credential?.userID == account.userID else { return }
                            usage = try await service.drinkingWaterUsage(skuID: selectedMode, credential: credential)
                            if usage.isEnded { break }
                        }
                        try Task.checkCancellation()
                    }
                    guard session.credential?.firstVerifiedAt == account.firstVerifiedAt else { return }
                    guard let settlementNumber = usage.settlementNumber else {
                        if usage.isEnded {
                            unlockMessage = "本次暂无可结算的用水记录。"
                        } else if waterEndRequested {
                            unlockMessage = "已发送结束指令，请稍后查询结算状态。"
                        } else if usage.isActive {
                            unlockMessage = "设备尚未确认用水结束。"
                        } else {
                            unlockMessage = "设备未返回可结算的用水状态，请在设备上确认。"
                        }
                        return
                    }
                    number = settlementNumber
                    waterSettlementNumber = settlementNumber
                }
                let result = try await ShowerPaymentService().createSettlement(preOrderNo: number, credential: credential)
                try Task.checkCancellation()
                guard session.credential?.firstVerifiedAt == account.firstVerifiedAt else { return }
                waterOrder = result
                if result.orderID == nil { unlockMessage = "订单正在生成，请稍后再查询。" }
            }
        } catch {
            guard !Task.isCancelled, session.credential?.firstVerifiedAt == account.firstVerifiedAt else { return }
            unlockMessage = waterSettlementNumber == nil
                ? "暂时无法查询设备用水状态，请稍后再试。"
                : "暂时无法取得结算订单，请稍后再试。"
        }
    }

    private func clearUnlock() {
        waterSettlementNumber = nil
        waterOrder = nil
        waterAction = nil
        waterEndRequested = false
        unlockReceipt = nil
        unlockAttempted = false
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
        request = ScanRequest(source: source)
    }

    private func inspect(_ input: ScanRequest) async {
        defer {
            if request?.id == input.id { request = nil }
        }
        guard let resolve else { return }
        do {
            let code: LaundryQRCode
            switch input.source {
            case .text(let text):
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
                code = try await Task.detached { try LaundryQRCodeReader().read(imageData: data) }.value
            #endif
            }
            try Task.checkCancellation()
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
            device = found
            if found.isWaterDevice || found.isWasher, found.modes.count == 1 { selectedMode = found.modes.first?.id }
        } catch {
            guard request?.id == input.id, !Task.isCancelled, !(error is CancellationError) else { return }
            switch error {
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

    #if os(iOS)
    private func openCamera() async {
        guard DataScannerViewController.isSupported else {
            issue = "此设备无法实时扫码，请从相册选图或粘贴二维码。"
            return
        }
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            issue = "未获得相机权限，可在系统设置打开，或从相册识别。"
            return
        }
        guard DataScannerViewController.isAvailable else {
            issue = "相机暂不可用，请从相册选图或粘贴二维码。"
            return
        }
        issue = nil
        showsCamera = true
    }
    #endif
}

#if os(iOS)
private struct LaundryCameraScanner: UIViewControllerRepresentable {
    let region: CGRect
    let finish: (Result<String, Error>) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finish: finish) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            recognizesMultipleItems: false, isHighlightingEnabled: true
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
#Preview("扫码用机 · 示例") {
    NavigationStack {
        LaundryScanView(example: .example)
    }
}
#endif
