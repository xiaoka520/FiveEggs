#if os(iOS)
import SwiftUI
import WUSTFoundation

extension UtilityDevice {
    // The official showalipay.html maps both QR hosts to the same nested qrCode.
    static func destination(for device: Self?) -> URL? {
        var link = "alipays://platformapi/startapp?appId=2019061465519660"
        if let device {
            link += "&page=pages%2Findex%2Findex%3FisShowAd%3Dfalse"
            link += "&query=qrCode%3Dhttps%3A%2F%2Fi.ilife798.com%2Fq%2F1%2F" + device.id
        }
        return URL(string: link)
    }
}

struct Life798Section: View {
    let session: LaundrySession
    var device: UtilityDevice? = nil
    @Environment(\.scenePhase) private var phase
    @State private var background = WaterBackgroundTime()
    @State private var dispensing = false
    @State private var status: UtilityClient.Device?
    @State private var issue: String?
    @State private var actionRevision = 0
    @State private var login = false
    @State private var checking = false
    @State private var choice: UtilityClient.Payment?
    @State private var confirming = false
    @State private var resultMessage: String?

    private struct Lookup: Equatable {
        let device: UtilityDevice?
        let token: UtilityCredential?
        let revision: Int
        let foreground: Bool
        let enabled: Bool
    }
    @Environment(\.openURL) private var openURL
    @State private var failed = false

    var body: some View {
        if let device {
            Section {
                let name = status?.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let merchant = status?.merchantName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                LaundryDeviceHeader(symbol: "drop.fill",
                                    title: name.isEmpty ? Text("慧生活798 饮水机") : Text(verbatim: name),
                                    location: merchant.isEmpty ? nil : Text(verbatim: merchant))
                .task(id: Lookup(device: device, token: session.life798Credential, revision: actionRevision,
                                 foreground: phase == .active, enabled: canQuery)) {
                    await observe(device)
                }
                .onChange(of: needsBackgroundTime, initial: true) {
                    background.update(needed: needsBackgroundTime)
                }
                .onDisappear { background.end() }
                .onChange(of: device) { resetLookup() }
                .onChange(of: session.life798Credential) { resetLookup() }
            }
        }
        if let device, session.life798Credential != nil {
            if session.life798Pending == device {
                Section {
                    if !dispensing, let record = session.dispenserRecord {
                        DeviceAttemptWarning(record: record) {
                            guard let token = session.life798Credential, !session.life798Busy,
                                  session.life798Pending == device else { throw CancellationError() }
                            try session.dispenserSlot(token).releaseAfterReview(record)
                            session.restoreDispenser()
                            resultMessage = nil
                            actionRevision += 1
                        }
                    }
                    Button("结束用水并结算", role: .destructive) { submit(device, payment: nil) }
                        .disabled(session.life798Busy)
                }
            } else if let status, !dispensing, session.life798Pending == nil, !status.payments.isEmpty {
                payments(device, status)
            }
            if session.life798Busy { Section { ProgressView() } }
            if let resultMessage { Section { Text(resultMessage) } }
        }
        Section {
            if session.life798Credential == nil {
                Button("登录慧生活798") { login = true }
                    .sheet(isPresented: $login) { LaundrySignInSheet(target: .life798(session)) }
            } else if device == nil {
                Button("退出慧生活798", role: .destructive) {
                    do { try session.setLife798Credential(nil); issue = nil }
                    catch { issue = campusErrorMessage(error) }
                }.disabled(session.life798Busy)
            } else {
                if status != nil {
                    LabeledContent("出水状态", value: dispensing
                                   ? String(localized: "正在出水") : String(localized: "未检测到出水"))
                }
                if checking { ProgressView("正在查询设备状态") }
            }
            if let issue { Text(issue).foregroundStyle(.secondary) }
            Button {
                guard let url = UtilityDevice.destination(for: device) else { failed = true; return }
                openURL(url) { failed = !$0 }
            } label: {
                Label("打开慧生活798小程序", systemImage: "arrow.up.right.square")
            }
        } header: {
            if device == nil { Text("慧生活798") }
        } footer: {
            if failed {
                Text("无法打开支付宝，请确认已安装支付宝。")
            } else if device == nil {
                Text("登录凭据仅在本机加密保存。")
            } else if session.life798Pending != nil && session.life798Pending != device {
                Text("请返回原设备结束用水。")
            }
        }

    }
    private var needsPolling: Bool {
        guard let device, session.life798Credential != nil else { return false }
        return session.life798Pending == device || dispensing
    }

    private var needsBackgroundTime: Bool {
        phase != .active && (needsPolling || session.life798Busy)
    }

    private var canQuery: Bool {
        !session.life798Busy && (phase == .active || background.granted)
    }

    private func resetLookup() {
        status = nil
        dispensing = false
        choice = nil
        resultMessage = nil
        confirming = false
    }

    private func observe(_ device: UtilityDevice) async {
        checking = false
        guard canQuery, let token = session.life798Credential else { return }
        var loadDetails = true
        var retryRead = false
        await WaterUsagePolling.run(every: WaterUsagePolling.drinkingWater) {
            guard loadDetails || needsPolling || retryRead else { return false }
            guard !Task.isCancelled, canQuery, session.life798Credential == token else { return false }
            checking = loadDetails && status == nil && !retryRead
            retryRead = false
            do {
                let result = try await (loadDetails
                    ? session.life798.fetchDeviceDetails(device, credential: token)
                    : session.life798.fetchDeviceStatus(device, credential: token))
                guard !Task.isCancelled, canQuery, session.life798Credential == token else { return false }
                guard [0, 1].contains(result.statusCode) else {
                    status = nil
                    choice = nil
                    issue = "设备状态未知，请先核对现场设备。"
                    checking = false
                    loadDetails = true
                    return needsPolling
                }
                if loadDetails {
                    status = result
                    if choice == nil || !result.payments.contains(where: { $0 == choice }) {
                        choice = result.payments.contains(.paymentAgreement) ? .paymentAgreement : result.payments.first
                    }
                    loadDetails = false
                }
                dispensing = result.isDispensing
                issue = nil
            } catch {
                guard !Task.isCancelled, session.life798Credential == token else { return false }
                guard !campusReadCancelled(error) else { checking = false; return false }
                let failure = WUSTOperation.utilityRead.failure(for: error)
                issue = campusErrorMessage(failure)
                retryRead = failure.category == .network && failure.isRetryable && phase == .active
                if failure.code == .expired {
                    try? session.setLife798Credential(nil)
                    checking = false
                    return false
                }
            }
            checking = false
            return needsPolling || retryRead
        }
    }

    @ViewBuilder private func payments(_ device: UtilityDevice, _ info: UtilityClient.Device) -> some View {
        Section {
            Picker(selection: $choice) {
                ForEach(info.payments, id: \.self) { method in
                    Text(method.title).tag(Optional(method))
                }
            } label: {
                Label("支付方式", systemImage: "creditcard")
            }
            .pickerStyle(.menu)
        }
        Section {
            Button("开始用水") { confirming = true }
                .disabled(choice == nil || session.life798Busy || info.name?.isEmpty != false)
                .alert("确认开始用水？", isPresented: $confirming) {
                    Button("取消", role: .cancel) {}
                    Button("确认用水并扣费", role: .destructive) {
                        if let choice { submit(device, payment: choice) }
                    }
                } message: {
                    Text(verbatim: [info.name, choice?.title, String(localized: "确认后可能立即出热水，按现场价格扣费。请先放好容器。")].compactMap { $0 }.joined(separator: "\n"))
                }
        } footer: {
            Text("请核对现场价格。使用支付宝免密支付需已签约。")
        }
    }

    private func submit(_ device: UtilityDevice, payment: UtilityClient.Payment?) {
        guard let credential = session.life798Credential, !session.life798Busy else { return }
        let slot: DeviceAttempt
        let record: DeviceAttempt.Record
        do {
            slot = try session.dispenserSlot(credential)
            if let payment {
                guard session.life798Pending == nil, status?.payments.contains(payment) == true,
                      !dispensing else { return }
                record = try slot.begin(mode: device.id)
                session.restoreDispenser()
            } else {
                guard session.life798Pending == device, let pending = session.dispenserRecord else { return }
                record = pending
            }
        } catch {
            session.restoreDispenser()
            resultMessage = String(localized: "请先核对设备和订单，勿重复操作。")
            return
        }
        session.life798Busy = true
        resultMessage = nil
        Task { @MainActor in
            defer {
                if payment != nil { slot.finishRequest(record) }
                session.life798Busy = false
                actionRevision += 1
            }
            do {
                if let payment {
                    guard session.life798Credential == credential, session.life798Pending == device else { return }
                    try await session.life798.startDispensing(device, payment: payment, credential: credential)
                    guard session.life798Credential == credential else { return }
                    resultMessage = String(localized: "请求已受理，请在设备旁确认出水并及时结束用水。")
                } else {
                    // Honor an explicit stop even if the view closes while the task is queued.
                    try await session.life798.endDispensing(device, credential: credential)
                    guard session.life798Credential == credential else { return }
                    let current = try await session.life798.fetchDeviceStatus(device, credential: credential)
                    guard session.life798Credential == credential, current.statusCode == 0 else {
                        resultMessage = String(localized: "结束请求已受理，请确认设备已停止出水。")
                        return
                    }
                    try slot.resolve(record)
                    session.restoreDispenser()
                    resultMessage = String(localized: "结束请求已受理，请确认设备已停止出水。")
                }
            } catch let failure as WUSTFailure where [.denied, .agreementRequired, .expired, .unavailable].contains(failure.code) {
                guard session.life798Credential == credential else { return }
                if payment != nil, failure.recovery != .checkResult {
                    try? slot.resolve(record)
                    session.restoreDispenser()
                }
                resultMessage = failure.localizedDescription
            } catch {
                guard session.life798Credential == credential else { return }
                resultMessage = String(localized: "结果未确认，请检查现场设备和小程序订单，勿重复启动。")
            }
        }
    }
}

private extension UtilityClient.Payment {
    var title: String {
        switch self {
        case .wallet: String(localized: "钱包支付")
        case .paymentAgreement: String(localized: "支付宝免密支付")
        }
    }
}
#endif
