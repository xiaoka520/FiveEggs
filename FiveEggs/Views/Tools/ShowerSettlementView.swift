import SwiftUI
import WebKit
import WUSTFoundation

struct LaundryCardPaymentRow: View {
    @Environment(CampusCardSession.self) private var card: CampusCardSession?

    static var cardLabel: some View {
        Label("校园一卡通", systemImage: "creditcard")
    }

    var body: some View {
        LabeledContent {
            if let card {
                let amount = card.paymentBalance?.formatted(.currency(code: "CNY")) ?? "—"
                Text("余额 \(amount)").rollingValue().maskCardBalanceInSwitcher()
            }
        } label: {
            Self.cardLabel
        }
        .task(id: card.map(ObjectIdentifier.init)) {
            await card?.refreshPaymentBalance()
        }
    }
}

struct ShowerSettlementView: View {
    @Environment(CampusCardSession.self) private var card: CampusCardSession?
    @Environment(\.scenePhase) private var scenePhase
    let session: LaundrySession
    let orderID: String
    let initialStatus: Int?
    let title: LocalizedStringKey
    let isWasherOrder: Bool
    let showsPaymentMethod: Bool
    let onPaid: () -> Void

    init(session: LaundrySession, orderID: String, initialStatus: Int?, title: LocalizedStringKey = "热水结算",
         isWasherOrder: Bool = false, showsPaymentMethod: Bool = true, onPaid: @escaping () -> Void = {}) {
        self.session = session
        self.orderID = orderID
        self.initialStatus = initialStatus
        self.title = title
        self.isWasherOrder = isWasherOrder
        self.showsPaymentMethod = showsPaymentMethod
        self.onPaid = onPaid
    }

    @State private var orderStatus: Int?
    @State private var paidAmount: Decimal?
    @State private var action: Action?
    @State private var message: LocalizedStringKey?
    @State private var cashier: Cashier?
    @State private var cashierClaim: UUID?

    private func closeClaim() {
        if let cashierClaim { session.endCashier(orderID, claim: cashierClaim) }
        cashierClaim = nil
    }

    private enum Action: Equatable {
        case pay, verify
    }

    private struct Cashier: Identifiable {
        let id = UUID()
        let payment: CampusCardPayment
    }

    private var status: Int? { orderStatus ?? initialStatus }
    private var paymentConfirmed: Bool { status == 2 || status == 3 }
    private var loginID: Date? { session.credential?.firstVerifiedAt }
    private var shouldPollPaymentStatus: Bool {
        scenePhase == .active && loginID != nil && action == nil && cashier == nil
            && (status == nil || status == 0 || status == 1)
    }

    static func isPayable(status: Int?, isWasherOrder: Bool) -> Bool {
        // A washer order can be awaiting its first payment with status 0.
        status == 1 || (isWasherOrder && status == 0)
    }

    var body: some View {
        Section(title) {
            if loginID == nil {
                Text("请返回物联网设备账户页面重新登录。")
            } else if action != nil {
                if action == .pay {
                    ProgressView("正在准备校园一卡通付款")
                        .frame(maxWidth: .infinity, alignment: .center)
                } else {
                    ProgressView("正在查询设备服务")
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            } else if status == 2 || status == 3 {
                Label("订单已付款", systemImage: "checkmark.circle")
                    .foregroundStyle(.teal)
                if !isWasherOrder, let paidAmount {
                    LabeledContent("本次实付") { Text(paidAmount, format: .currency(code: "CNY")).rollingValue() }
                }
                if isWasherOrder, status == 2 {
                    Button("刷新订单状态") { action = .verify }
                }
            } else {
                if Self.isPayable(status: status, isWasherOrder: isWasherOrder) || (isWasherOrder && status == nil) {
                    if showsPaymentMethod {
                        LaundryCardPaymentRow()
                    }
                    if isWasherOrder {
                        Text("洗衣订单已创建，请关好洗衣机门。")
                        Button("已关门，继续付款") { action = .pay }
                    } else {
                        Button("打开一卡通收银台") { action = .pay }
                    }
                }
                if isWasherOrder {
                    Button("查询支付结果") { action = .verify }
                } else if !Self.isPayable(status: status, isWasherOrder: false), message == nil {
                    if status == nil || status == 0 {
                        Text("正在确认订单状态").foregroundStyle(.secondary)
                    } else {
                        Text("该订单当前无法支付。").foregroundStyle(.secondary)
                    }
                }
            }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
        }
        .modifier(AccessibleDetailLayout())
        .onChange(of: loginID) {
            closeClaim()
            action = nil
            cashier = nil
            message = nil
            orderStatus = nil
            paidAmount = nil
        }
        .task(id: loginID) {
            // An immediately settled water order only includes its ID and status.
            if !isWasherOrder, !showsPaymentMethod, initialStatus == 2 || initialStatus == 3,
               let account = session.credential, paidAmount == nil {
                if let snapshot = try? await session.authorized({ credential in
                    try await fetchStatus(service: ShowerPaymentService(), credential: credential, account: account)
                }), snapshot.order.orderStatus == 2 || snapshot.order.orderStatus == 3 {
                    recordPayment(snapshot.order)
                }
            } else if !isWasherOrder, loginID != nil, initialStatus == nil, orderStatus == nil, action == nil {
                action = .verify
            }
        }
        .task(id: paymentConfirmed) {
            if paymentConfirmed, loginID != nil {
                onPaid()
                await card?.refreshPaymentBalance(afterPayment: true)
            }
        }
        .task(id: action) {
            if let action { await perform(action) }
        }
        .task(id: shouldPollPaymentStatus) {
            if shouldPollPaymentStatus { await pollPaymentStatus() }
        }
        .onDisappear { if cashier == nil { closeClaim() } }
        .sheet(item: $cashier, onDismiss: {
            closeClaim()
            if loginID != nil { action = .verify }
        }) { cashier in
            CashierSheet(payment: cashier.payment) { self.cashier = nil }
        }
    }

    private func pollPaymentStatus() async {
        guard let account = session.credential else { return }
        let service = ShowerPaymentService()
        var queryImmediately = isWasherOrder
        while !Task.isCancelled, shouldPollPaymentStatus {
            do {
                if !queryImmediately {
                    try await Task.sleep(for: .seconds(isWasherOrder ? 1 : 5))
                }
                queryImmediately = false
                guard shouldPollPaymentStatus else { return }
                let snapshot = try await session.authorized { credential in
                    try await fetchStatus(service: service, credential: credential, account: account)
                }
                guard !Task.isCancelled, shouldPollPaymentStatus else { return }
                try checkAccount(account)
                let latest = snapshot.order.orderStatus
                if latest != status, Self.acceptsStatus(latest, after: status) {
                    recordPayment(snapshot.order)
                    message = nil
                    LaundryDiagnostics.record("automatic payment status: \(latest)")
                    if isWasherOrder { await updateWasher(snapshot) }
                }
            } catch {
                guard !Task.isCancelled, shouldPollPaymentStatus,
                      loginID == account.firstVerifiedAt, session.credential?.userID == account.userID else { return }
                LaundryDiagnostics.failure("automatic payment status", error)
            }
        }
    }

    static func acceptsStatus(_ new: Int, after previous: Int?) -> Bool {
        switch previous {
        case 3: new == 3
        case 2: new == 2 || new == 3
        default: true
        }
    }

    private func recordPayment(_ order: LaundryOrder) {
        guard Self.acceptsStatus(order.orderStatus, after: status) else { return }
        orderStatus = order.orderStatus
        if order.orderStatus == 2 || order.orderStatus == 3 {
            paidAmount = order.payPrice
        }
    }

    private func updateWasher(_ snapshot: LaundryOrderSnapshot) async {
        let status = snapshot.order.orderStatus
        if isWasherOrder, status == 2 || status == 3 {
            session.recordWasherPayment(orderID: orderID, status: status)
        }
        #if os(iOS)
        if LaundryLiveActivities.autoStart, snapshot.order.isRunningWasher,
           let end = snapshot.estimatedEnd, end > .now {
            try? await session.startActivity(snapshot)
        }
        #endif
    }

    private func perform(_ action: Action) async {
        guard let account = session.credential else {
            self.action = nil
            return
        }
        message = nil
        defer {
            if !Task.isCancelled, self.action == action { self.action = nil }
        }
        let service = ShowerPaymentService()
        var step = "payment status query"
        LaundryDiagnostics.record("payment status requested: opening cashier=\(action == .pay)")
        do {
            try await session.authorized { credential in
                let snapshot = try await fetchStatus(service: service, credential: credential, account: account)

                guard Self.acceptsStatus(snapshot.order.orderStatus, after: status) else { return }
                recordPayment(snapshot.order)
                LaundryDiagnostics.record("payment status: \(snapshot.order.orderStatus)")
                await updateWasher(snapshot)
                try checkAccount(account)
                guard status != 2 && status != 3 else { return }
                guard Self.isPayable(status: status, isWasherOrder: isWasherOrder) else {
                    if isWasherOrder || action == .pay { message = "该订单当前无法支付。" }
                    return
                }
                guard action == .pay else {
                    message = isWasherOrder ? "订单待付款。" : "设备服务尚未确认付款。"
                    return
                }
                guard self.action == .pay, cashier == nil else { return }
                step = "cashier preparation"
                let claim = try session.claimCashier(orderID)
                defer { if cashierClaim != claim { session.endCashier(orderID, claim: claim) } }
                let payment = try await service.prepareCampusCardPayment(orderID: orderID, credential: credential)
                try checkAccount(account)
                // Only the payment data is prepared here. The non-persistent WebKit browser
                // belongs to CashierSheet and is not created until that sheet is displayed.
                cashierClaim = claim
                cashier = Cashier(payment: payment)
                LaundryDiagnostics.record("cashier ready")
            }
        } catch {
            guard !Task.isCancelled, loginID == account.firstVerifiedAt else { return }
            if let paymentError = error as? ShowerPaymentError {
                LaundryDiagnostics.record("\(step) failed: \(paymentError)")
            } else {
                LaundryDiagnostics.failure(step, error)
            }
            if error is DeviceAttempt.Failure || (error as? WUSTFailure)?.recovery == .checkResult {
                message = "操作结果尚未确认，请先查询订单状态，勿重复付款。"
                return
            }
            message = action == .verify
                ? "暂时无法查询订单状态，请稍后重试。"
                : "暂时无法打开一卡通收银台，请稍后重试。"
        }
    }

    private func fetchStatus(service: ShowerPaymentService, credential: LaundryCredential, account: LaundryCredential) async throws -> LaundryOrderSnapshot {
        let snapshot = try await service.fetchPaymentStatus(orderID: orderID, credential: credential)
        try checkAccount(account)
        guard snapshot.order.id == orderID else { throw WUSTOperation.showerPayment.failure(for: WUSTFailureReason.business(.unconfirmed)) }
        return snapshot
    }

    private func checkAccount(_ account: LaundryCredential) throws {
        try Task.checkCancellation()
        guard loginID == account.firstVerifiedAt, session.credential?.userID == account.userID else {
            throw CancellationError()
        }
    }
}

private struct CashierSheet: View {
    let payment: CampusCardPayment
    let close: () -> Void

    /// Owned only by the presented sheet. Dismissing the sheet releases this browser;
    /// constructing the parent settlement section never creates a WKWebView.
    @State private var browser = WebKitBrowserOwner()

    var body: some View {
        ViewportNavigationSheet {
            ToolLoginBrowser(webView: browser.webView, url: payment.cashierURL, loadState: browser.loadState)
                .id(browser.preparation)
                .navigationTitle("一卡通收银台")
                .fiveEggsSheetTitle()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭", action: close)
                    }
                }
        }
        .task(id: browser.preparation) {
            guard browser.webView == nil else { return }
            browser.prepare { WebKitLifecycle.makeNonPersistentWebView() }
        }
        .onAppear { LaundryDiagnostics.record("cashier sheet opened") }
        .onDisappear { LaundryDiagnostics.record("cashier sheet closed") }
    }
}
