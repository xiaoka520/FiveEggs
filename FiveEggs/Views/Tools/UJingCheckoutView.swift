#if os(iOS)
import AlipaySDK
import PhotosUI
import SwiftUI
import WUSTFoundation

@MainActor
enum UJingAlipay {
    static let scheme = "fiveeggs-ujing-pay"
    static let returned = Notification.Name("FiveEggs.UJingAlipayReturned")

    static func launch(_ order: String) {
        LaundryDiagnostics.ujing("alipay.launch")
        AlipaySDK.defaultService().payOrder(order, fromScheme: scheme) { _ in
            Task { @MainActor in NotificationCenter.default.post(name: returned, object: nil) }
        }
    }

    static func handle(_ url: URL) -> Bool {
        guard url.scheme == scheme, url.host == "safepay" else { return false }
        LaundryDiagnostics.ujing("alipay.return")
        AlipaySDK.defaultService().processOrder(withPaymentResult: url) { _ in
            Task { @MainActor in NotificationCenter.default.post(name: returned, object: nil) }
        }
        return true
    }
}

struct UJingCheckoutView: View {
    let session: LaundrySession
    let service: UJingDiscovery
    let version: Date
    @State var initialCode: String? = nil
    var onWasherResolved: (() -> Void)? = nil
    var onPangguai: ((LaundryQRCode) -> Void)? = nil
    @State private var consumedCode = false
    @Environment(\.scenePhase) private var scene
    @State private var dispenser: Life798Device?
    @State private var washer: UJingWasher?
    @State private var selected: UJingProgram?
    @State private var orderID: String?
    @State private var bill: UJingBill?
    @State private var submitting = false
    @State private var paying = false
    @State private var paid = false
    @State private var busy = false
    @State private var confirmOrder = false
    @State private var confirmPay = false
    @State private var confirmCancel = false
    @State private var visitingAlipay = false
    @State private var cancelled = false
    @Environment(\.openURL) private var openURL
    @State private var issue: String?

    var body: some View {
        FiveEggsGroupedPage {
            if orderID == nil && !submitting {
                LaundryScanActions(opensCamera: initialCode == nil, onText: { code in
                    run { try await route(LaundryDeviceCode.select([code])) }
                }, onPhoto: { photo in
                    run {
                        guard let data = try await photo.loadTransferable(type: Data.self) else {
                            throw UJingCheckoutError.invalidCode
                        }
                        try await route(LaundryDeviceCode.read(data))
                    }
                })
                .disabled(busy)
            }
            if busy {
                Section { ProgressView("正在处理…").frame(maxWidth: .infinity) }
            }
            if let issue {
                Section { Label(issue, systemImage: "exclamationmark.circle").foregroundStyle(.secondary) }
            }
            if let dispenser { Life798Section(session: session, device: dispenser) }
            if let washer {
                Section {
                    LaundryDeviceHeader(symbol: "washer", title: Text("\(washer.deviceNo) 号洗衣机"),
                                        location: Text(verbatim: washer.storeName))
                    if let id = orderID {
                        LabeledContent(bill?.orderNumber == nil ? "订单 ID" : "订单号", value: bill?.orderNumber ?? id)
                    }
                }
                if cancelled {
                    Text("订单已取消")
                } else if paid {
                    if let orderID {
                        UJingStartSection(session: session, service: service, version: version,
                                          washer: washer, orderID: orderID)
                    }
                } else if let id = orderID {
                    paymentSection(id, washer)
                } else if washer.canOrder && !washer.programs.isEmpty && !submitting {
                    modes(washer)
                } else if !submitting {
                    Text(washer.reason ?? "暂无可用洗衣模式，请在 U 净中查看。")
                }
            }
        }
        .task {
            guard !consumedCode, let initialCode else { return }
            consumedCode = true
            run { try await scan(initialCode) }
        }
        .navigationTitle("扫码用机")
        .fiveEggsInlineTitle()
        .navigationBarBackButtonHidden(busy && (submitting || paying))
        .onReceive(NotificationCenter.default.publisher(for: UJingAlipay.returned)) { _ in checkReturn() }
        .onChange(of: scene) { if scene == .active { checkReturn() } }
        .alert("确认创建洗衣订单？", isPresented: $confirmOrder) {
            Button("取消", role: .cancel) {}
            Button("创建订单") {
                guard let washer, let selected, !submitting, orderID == nil else { return }
                run {
                    submitting = true
                    let id = try await session.authorizedUJing("createOrder") {
                        try await service.createWasherOrder(washer: washer, program: selected, credential: $0)
                    }
                    orderID = id
                    submitting = false
                    try await loadBill(id, washer)
                }
            }
        } message: { Text(summary) }
        .alert("确认取消洗衣订单？", isPresented: $confirmCancel) {
            Button("保留订单", role: .cancel) {}
            Button("取消订单", role: .destructive) {
                guard let current = bill, current.pending, !paying, !paid, !cancelled else { return }
                run {
                    bill = nil
                    do {
                        try await session.authorizedUJing("cancelOrder") {
                            try await service.cancelWasherOrder(bill: current, credential: $0)
                        }
                        guard session.ujingModifiedAt == version else { return }
                        cancelled = true
                        await session.refreshUJingRunning()
                    } catch {
                        issue = "未能确认取消结果，请刷新订单核对状态。"
                    }
                }
            }
        } message: {
            if let washer { Text("\(washer.storeName) \(washer.deviceNo) 号，取消后将释放预约。") }
        }
        .alert("确认使用支付宝付款？", isPresented: $confirmPay) {
            Button("取消", role: .cancel) {}
            Button("前往支付宝") {
                guard let bill, bill.canPayDirectly, !paying, !paid else { return }
                run {
                    paying = true
                    let action = try await session.authorizedUJing("prepareAlipay") { try await service.prepareAlipay(bill: bill, credential: $0) }
                    guard session.ujingModifiedAt == version else { return }
                    switch action {
                    case .openCashier(let value): UJingAlipay.launch(value)
                    case .openAlipayURL(let url):
                        visitingAlipay = true
                        paying = false
                        if !(await UIApplication.shared.open(url)) {
                            visitingAlipay = false
                            issue = "无法打开支付宝，请确认已安装并在 U净生活中核对订单。"
                        }
                    case .checkStatus: try await verify(bill.orderID)
                    }
                }
            }
        } message: { Text(summary) }
    }

    @ViewBuilder private func modes(_ device: UJingWasher) -> some View {
        Section("洗衣模式") {
            ForEach(device.programs) { mode in
                Button {
                    selected = mode
                } label: {
                    LaundryModeRow(name: Text(verbatim: mode.name),
                                   detail: mode.minutes.map { Text("\($0) 分钟") },
                                   price: price(mode.priceFen), selected: selected?.id == mode.id)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected?.id == mode.id ? .isSelected : [])
            }
        }
        .disabled(busy)
        Section("支付方式") {
            Label("支付宝", systemImage: "creditcard")
        }
        Section {
            Button("创建洗衣订单") { confirmOrder = true }
                .disabled(busy || selected == nil)
        } footer: {
            if device.supportsBluetoothStart {
                Text("付款后请在机器旁确认蓝牙启动。")
            } else {
                Text("这台机器无法在五颗蛋中蓝牙启动。请先确认可以使用 U 净官方应用启动，再下单。")
            }
        }
    }

    private func paymentSection(_ id: String, _ device: UJingWasher) -> some View {
        Section {
            if let bill {
                if let mode = device.programs.first(where: { $0.id == bill.programID }) ?? selected {
                    LabeledContent("洗衣模式", value: mode.name)
                }
            }
            LabeledContent("应付金额") {
                Text(bill.map { price($0.amountFen) } ?? "—").rollingValue()
            }
            if let remark = bill?.statusRemark {
                LabeledContent("订单状态", value: remark)
            }
            if paying {
                Button("查询付款结果") { run { try await verify(id) } }
            } else {
                if let bill, bill.pending {
                    if bill.canPayDirectly {
                        Button("支付宝付款", systemImage: "creditcard") { confirmPay = true }
                    } else if bill.amountFen > 0 {
                        Button("打开支付宝 U净生活", systemImage: "arrow.up.right.square") {
                            guard let url = URL(string: "alipays://platformapi/startapp?appId=2021002174638299&page=pages/home/home") else { return }
                            visitingAlipay = true
                            openURL(url) { opened in
                                if !opened {
                                    visitingAlipay = false
                                    issue = "请在支付宝搜索“U净生活”，进入我的订单付款。"
                                }
                            }
                        }
                        Text("在小程序的订单中核对设备和金额后付款，返回时自动刷新。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Button("刷新订单") { run { try await loadBill(id, device) } }
                if bill?.pending == true {
                    Button("取消订单", role: .destructive) { confirmCancel = true }
                }
            }
        } footer: {
            Text("付款不会自动启动设备。付款结果未确认时，请勿重复支付。")
        }
        .disabled(busy)
    }

    private var summary: String {
        guard let washer else { return "" }
        let mode = washer.programs.first { $0.id == bill?.programID } ?? selected
        let amount = (bill?.amountFen ?? mode?.priceFen).map(price) ?? "—"
        return "\(washer.storeName) \(washer.deviceNo) 号\n\(mode?.name ?? "") \(amount)\n付款后请在机器旁确认启动。"
    }

    private func price(_ fen: Int) -> String { String(format: "¥%.2f", Double(fen) / 100) }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard !busy, session.ujingModifiedAt == version else { return }
        if orderID == nil && !submitting {
            dispenser = nil
        }
        busy = true
        issue = nil
        Task { @MainActor in
            defer { busy = false }
            do { try await work() }
            catch {
                LaundryDiagnostics.ujingFailure("checkout", error)
                if submitting { issue = "下单结果未确认，请返回查看本人订单，勿重复下单。" }
                else if paying { issue = "付款结果未确认，请查询订单，勿重复支付。" }
                else if error as? LaundryDeviceStartError == .ambiguousQRCodes {
                    issue = String(localized: "照片中有多个设备码，请只保留目标机器的二维码。")
                }
                else if error is LaundryDeviceStartError { issue = UJingCheckoutError.invalidCode.localizedDescription }
                else if error is UJingError || error is UJingCheckoutError { issue = error.localizedDescription }
                else { issue = "操作未完成，请检查网络或二维码。" }
            }
        }
    }

    private func route(_ code: LaundryDeviceCode) async throws {
        try Task.checkCancellation()
        switch code {
        case .life798(let water):
            washer = nil
            selected = nil
            dispenser = water
        case .ujing(let link): try await scan(link)
        case .pangguai(let value):
            guard let onPangguai else { throw UJingCheckoutError.invalidCode }
            onPangguai(value)
        }
    }

    func scanAndRecord(_ code: String, preferences: LaundryPreferences) async throws -> UJingWasher {
        guard session.ujingModifiedAt == version else { throw CancellationError() }
        let device = try await session.authorizedUJing("scanWasher") { try await service.scanWasher(qrCode: code, credential: $0) }
        guard session.ujingModifiedAt == version else { throw CancellationError() }
        preferences.recordWasher(id: device.deviceID, storeName: device.storeName, deviceNo: device.deviceNo)
        return device
    }

    private func scan(_ code: String) async throws {
        washer = nil
        selected = nil
        let device = try await scanAndRecord(code, preferences: session.ujingPreferences)
        try Task.checkCancellation()
        onWasherResolved?()
        washer = device
        LaundryDiagnostics.ujing("washer.saved")
        if let id = device.existingOrderID {
            orderID = id
            try await loadBill(id, device)
        }
    }

    private func loadBill(_ id: String, _ device: UJingWasher) async throws {
        guard session.ujingModifiedAt == version else { return }
        bill = nil
        let current = try await session.authorizedUJing("bill") { try await service.fetchBill(orderID: id, washer: device, credential: $0) }
        if let selected, let mode = current.programID, mode != selected.id { throw UJingCheckoutError.mismatch }
        guard session.ujingModifiedAt == version else { return }
        bill = current
        paid = current.paid
    }

    private func checkReturn() {
        if visitingAlipay, let orderID, let washer {
            visitingAlipay = false
            run {
                try await loadBill(orderID, washer)
                await session.refreshUJingRunning()
            }
            return
        }
        guard paying, !paid, let orderID else { return }
        run { try await verify(orderID) }
    }

    private func verify(_ id: String) async throws {
        for attempt in 0..<3 {
            if attempt > 0 { try await Task.sleep(for: .seconds(2)) }
            guard version == session.ujingModifiedAt else { return }
            if try await session.authorizedUJing("paymentStatus", { try await service.isPaymentConfirmed(orderID: id, credential: $0) }) {
                LaundryDiagnostics.ujing("payment.confirmed")
                paid = true
                await session.refreshUJingRunning()
                return
            }
        }
        LaundryDiagnostics.ujing("payment.unconfirmed")
        issue = "尚未确认付款。如已取消，请在 U 净中核对订单。"
    }
}

private struct UJingStartSection: View {
    let session: LaundrySession
    let service: UJingDiscovery
    let version: Date
    let washer: UJingWasher
    let orderID: String
    @Environment(\.scenePhase) private var scene
    @State private var status: Int?
    @State private var message: String?
    @State private var confirm = false
    @State private var starting = false
    @State private var checking = false
    @State private var sent = false
    @State private var operation: Task<Void, Never>?

    var body: some View {
        Section {
            Label("付款已确认", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            if starting {
                ProgressView("正在连接洗衣机并核对订单…")
            } else if let status, [21, 22, 24, 30, 40].contains(status) {
                Label(status == 40 ? "正在洗衣" : status == 30 ? "正在自洁" : "设备启动中",
                      systemImage: "washer")
            } else if !washer.supportsBluetoothStart {
                Text("无法确认这台机器的蓝牙模块，请在 U 净官方应用中启动。")
            } else if status == 20 && !sent {
                Button("蓝牙启动洗衣机", systemImage: "play.fill") { confirm = true }
                    .disabled(checking)
            }
            if let message { Text(message).foregroundStyle(.secondary) }
            if !starting {
                Button("刷新订单状态", systemImage: "arrow.clockwise") {
                    operation = Task { await refresh() }
                }.disabled(checking)
            }
        } footer: {
            if washer.supportsBluetoothStart && status == 20 && !sent {
                Text("请靠近机器，确认衣物已放好、机门已关好。无法匹配时请使用 U 净官方应用。")
            }
        }
        .alert("确认启动洗衣机？", isPresented: $confirm) {
            Button("取消", role: .cancel) {}
            Button("确认启动") {
                guard !starting, !checking, !sent, status == 20,
                      scene == .active, version == session.ujingModifiedAt else { return }
                starting = true
                message = nil
                operation = Task { await start() }
            }
        } message: {
            Text("\(washer.storeName) \(washer.deviceNo) 号\n请核对机身编号并确认机门已关好。")
        }
        .task { await refresh() }
        .onDisappear { operation?.cancel() }
        .onChange(of: scene) { if scene == .background { operation?.cancel() } }
        .onChange(of: session.ujingModifiedAt) { operation?.cancel() }
    }

    private func refresh() async {
        guard !starting, !checking, version == session.ujingModifiedAt else { return }
        checking = true
        defer { checking = false }
        do {
            let detail = try await session.authorizedUJing("orderDetail") {
                try await service.fetchOrderDetail(orderID: orderID, credential: $0)
            }
            guard detail.deviceID == washer.deviceID else { throw UJingBluetoothError.notReady }
            status = detail.status
            if let status, [21, 22, 24, 30, 40].contains(status) {
                sent = true
                message = nil
            } else if sent {
                message = UJingBluetoothError.uncertain.localizedDescription
            } else {
                message = status == 20 ? nil : (detail.statusRemark ?? "当前订单暂不可启动。")
            }
        } catch {
            status = nil
            message = "无法核对设备和订单，请刷新后再试。"
        }
    }

    private func start() async {
        defer { starting = false }
        do {
            try Task.checkCancellation()
            guard version == session.ujingModifiedAt else { return }
            let detail = try await session.authorizedUJing("bluetoothStart") {
                try await service.startBluetoothWasher(washer, orderID: orderID, credential: $0)
            }
            sent = true
            status = detail.status
            await session.refreshUJingRunning()
        } catch let error as UJingBluetoothError {
            if error == .uncertain { sent = true }
            if error == .notReady { status = nil }
            message = error.localizedDescription
        } catch let error as UJingError {
            message = error.localizedDescription
        } catch {
            message = "连接未完成，请核对机身和订单状态后再操作。"
        }
    }
}
#endif
