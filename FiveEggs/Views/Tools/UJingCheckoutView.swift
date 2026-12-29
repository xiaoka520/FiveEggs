#if os(iOS)
import AlipaySDK
import AVFoundation
import PhotosUI
import SwiftUI
import Vision
import VisionKit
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
    @Environment(\.scenePhase) private var scene
    @State private var camera = false
    @State private var afterCamera = false
    @State private var photos = false
    @State private var photo: PhotosPickerItem?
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
    @State private var issue: String?

    var body: some View {
        List {
            if let washer {
                Section {
                    Label("\(washer.storeName) \(washer.deviceNo) 号", systemImage: "washer")
                    if let id = orderID { LabeledContent("订单号", value: id) }
                }
                if paid {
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
            if busy { ProgressView("正在处理…") }
            if let issue { Text(issue).foregroundStyle(.secondary) }
            if !busy && orderID == nil && !submitting {
                Section {
                    Button(washer == nil ? "扫描机身二维码" : "重新扫码", systemImage: "qrcode.viewfinder") {
                        Task { await openCamera() }
                    }
                    Button("从相册识别", systemImage: "photo") { photos = true }
                } footer: {
                    Text("仅支持 U 净洗衣机。支持蓝牙启动的设备需在机器旁确认启动。")
                }
            }
        }
        .navigationTitle("U 净洗衣")
        .navigationBarBackButtonHidden(busy && (submitting || paying))
        .sheet(isPresented: $camera, onDismiss: {
            if afterCamera { afterCamera = false; photos = true }
        }) {
            LaundryCameraSheet(close: { camera = false }, choosePhoto: {
                afterCamera = true
                camera = false
            }) { result in
                guard camera else { return }
                camera = false
                run { try await scan(result.get()) }
            }
        }
        .photosPicker(isPresented: $photos, selection: $photo, matching: .images)
        .onChange(of: photo) {
            guard let photo else { return }
            self.photo = nil
            run {
                guard let data = try await photo.loadTransferable(type: Data.self) else { throw UJingCheckoutError.invalidCode }
                let code = try await Self.readCode(data)
                try await scan(code)
            }
        }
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
        .alert("确认使用支付宝付款？", isPresented: $confirmPay) {
            Button("取消", role: .cancel) {}
            Button("前往支付宝") {
                guard let bill, !paying, !paid else { return }
                run {
                    paying = true
                    let action = try await session.authorizedUJing("prepareAlipay") { try await service.prepareAlipay(bill: bill, credential: $0) }
                    guard session.ujingModifiedAt == version else { return }
                    switch action {
                    case .openCashier(let value): UJingAlipay.launch(value)
                    case .openAlipayURL(let url):
                        if !(await UIApplication.shared.open(url)) {
                            paying = false
                            issue = "无法打开支付宝，请确认已安装并在 U净生活中核对订单。"
                        }
                    case .checkStatus: try await verify(bill.orderID)
                    }
                }
            }
        } message: { Text(summary) }
    }

    @ViewBuilder private func modes(_ device: UJingWasher) -> some View {
        if !device.supportsBluetoothStart {
            Section { Text("这台机器无法在五颗蛋中蓝牙启动。请先确认可以使用 U 净官方应用启动，再下单。") }
        }
        Section("选择洗衣模式") {
            ForEach(device.programs) { mode in
                Button {
                    selected = mode
                    confirmOrder = true
                } label: {
                    HStack {
                        Text(mode.name)
                        if let minutes = mode.minutes { Text("\(minutes) 分钟").foregroundStyle(.secondary) }
                        Spacer()
                        Text(price(mode.priceFen)).monospacedDigit()
                    }
                }
                .disabled(busy)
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
            if paying {
                Button("查询付款结果") { run { try await verify(id) } }
            } else if let bill, !bill.paid && bill.amountFen > 0 {
                Button("支付宝付款", systemImage: "creditcard") { confirmPay = true }
            } else {
                Button("刷新订单") { run { try await loadBill(id, device) } }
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
        busy = true
        issue = nil
        Task { @MainActor in
            defer { busy = false }
            do { try await work() }
            catch {
                LaundryDiagnostics.ujingFailure("checkout", error)
                if submitting { issue = "下单结果未确认，请返回查看本人订单，勿重复下单。" }
                else if paying { issue = "付款结果未确认，请查询订单，勿重复支付。" }
                else if error is UJingError || error is UJingCheckoutError { issue = error.localizedDescription }
                else { issue = "操作未完成，请检查网络或二维码。" }
            }
        }
    }

    private func openCamera() async {
        guard DataScannerViewController.isSupported, await AVCaptureDevice.requestAccess(for: .video),
              DataScannerViewController.isAvailable else {
            LaundryDiagnostics.ujing("camera.unavailable")
            issue = "相机不可用，请检查权限或从相册识别。"
            return
        }
        camera = true
    }

    @concurrent static func readCode(_ data: Data) async throws -> String {
        try Task.checkCancellation()
        let results = try LaundryQRCodeReader().payloads(imageData: data)
        try Task.checkCancellation()
        guard results.count == 1, let value = results.first else { throw UJingCheckoutError.invalidCode }
        return value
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
        washer = device
        LaundryDiagnostics.ujing("washer.saved")
        if let id = device.existingOrderID {
            orderID = id
            try await loadBill(id, device)
        }
    }

    private func loadBill(_ id: String, _ device: UJingWasher) async throws {
        guard session.ujingModifiedAt == version else { return }
        let current = try await session.authorizedUJing("bill") { try await service.fetchBill(orderID: id, washer: device, credential: $0) }
        if let selected, let mode = current.programID, mode != selected.id { throw UJingCheckoutError.mismatch }
        bill = current
        paid = current.paid
    }

    private func checkReturn() {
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
