import SwiftUI
import WebKit
import WUSTFoundation

struct ShowerSettlementView: View {
    let session: LaundrySession
    let orderID: String
    let initialStatus: Int?
    let title: LocalizedStringKey
    let isWasherOrder: Bool

    init(session: LaundrySession, orderID: String, initialStatus: Int?, title: LocalizedStringKey = "热水结算",
         isWasherOrder: Bool = false) {
        self.session = session
        self.orderID = orderID
        self.initialStatus = initialStatus
        self.title = title
        self.isWasherOrder = isWasherOrder
    }

    @State private var orderStatus: Int?
    @State private var action: Action?
    @State private var message: LocalizedStringKey?
    @State private var cashier: Cashier?

    private enum Action: Equatable {
        case pay, verify
    }

    private struct Cashier: Identifiable {
        let id = UUID()
        let payment: CampusCardPayment
    }

    private var status: Int? { orderStatus ?? initialStatus }
    private var loginID: Date? { session.credential?.firstVerifiedAt }

    static func isPayable(status: Int?, isWasherOrder: Bool) -> Bool {
        // A washer order can be awaiting its first payment with status 0.
        status == 1 || (isWasherOrder && status == 0)
    }

    var body: some View {
        Section(title) {
            if loginID == nil {
                Text("请返回物联网设备账户页面重新登录。")
            } else if action != nil {
                ProgressView("正在查询设备服务")
            } else if status == 2 || status == 3 {
                Label("订单已付款", systemImage: "checkmark.circle")
                    .foregroundStyle(.teal)
                if status == 2 {
                    Button("刷新订单状态") { action = .verify }
                }
            } else {
                if Self.isPayable(status: status, isWasherOrder: isWasherOrder) || (isWasherOrder && status == nil) {
                    LabeledContent("支付方式", value: "校园一卡通")
                    Button("打开一卡通收银台") { action = .pay }
                }
                Button("查询支付结果") { action = .verify }
            }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
        }
        .onChange(of: loginID) {
            action = nil
            cashier = nil
            message = nil
            orderStatus = nil
        }
        .task(id: loginID) {
            if loginID != nil, initialStatus == nil, orderStatus == nil, action == nil {
                action = .verify
            }
        }
        .task(id: action) {
            if let action { await perform(action) }
        }
        .sheet(item: $cashier, onDismiss: {
            if loginID != nil { action = .verify }
        }) { cashier in
            CashierSheet(payment: cashier.payment) { self.cashier = nil }
        }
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
        do {
            try await session.authorized { credential in
                let snapshot = try await service.fetchPaymentStatus(orderID: orderID, credential: credential)
                try checkAccount(account)
                guard snapshot.order.id == orderID else {
                    throw ShowerPaymentError.invalidResponse
                }

                orderStatus = snapshot.order.orderStatus
                if status == 3 {
                    session.finishWasherCheckout(orderID: orderID)
                }
                #if os(iOS)
                if LaundryLiveActivities.autoStart, snapshot.order.isRunningWasher,
                   let end = snapshot.estimatedEnd, end > .now {
                    try? await session.startActivity(snapshot)
                }
                #endif
                guard status != 2 && status != 3 else { return }
                guard Self.isPayable(status: status, isWasherOrder: isWasherOrder) else {
                    message = "该订单当前无法支付。"
                    return
                }
                guard action == .pay else {
                    message = "设备服务尚未确认付款。"
                    return
                }
                let payment = try await service.prepareCampusCardPayment(orderID: orderID, credential: credential)
                try checkAccount(account)
                // Only the payment data is prepared here. The non-persistent WebKit browser
                // belongs to CashierSheet and is not created until that sheet is displayed.
                cashier = Cashier(payment: payment)
            }
        } catch {
            guard !Task.isCancelled, loginID == account.firstVerifiedAt else { return }
            message = action == .verify
                ? "暂时无法查询订单状态，请稍后重试。"
                : "暂时无法打开一卡通收银台，请稍后重试。"
        }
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
        NavigationStack {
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
    }
}
