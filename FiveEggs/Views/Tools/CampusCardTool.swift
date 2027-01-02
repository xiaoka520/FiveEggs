import SwiftUI
import WUSTFoundation

struct CampusCardTool: View {
    let session: CampusCardSession
    @State private var remember = true
    @Environment(\.scenePhase) private var scenePhase

    @State private var showLogin = false

    var body: some View {
        VStack(spacing: 0) {
            if session.closed || !session.checked {
                Color.clear
            } else if session.signedIn || session.expired || session.restoring {
                if !session.restoring {
                    if session.expired {
                        recoveryPrompt
                    } else if let notice = session.notice {
                        Text(notice).font(.footnote).foregroundStyle(.secondary).padding()
                    }
                }
                if !session.expired || session.restoring || session.summary.hasReadings {
                    CampusCardSummary(result: session.summary, selection: session.selection,
                                      expired: session.expired || session.restoring,
                                      canEdit: session.canEditMeters, saving: session.savingDefault, meterNotice: session.meterNotice,
                                      services: session, load: session.locations, select: session.select)
                } else {
                    Spacer()
                }
            } else {
                loginForm(compact: false)
            }
        }
        .toolbar {
            if session.signedIn && !session.expired && !session.restoring {
                Button("刷新余额", systemImage: "arrow.clockwise") { session.refresh() }
                    .disabled(session.loading)
            }
            if session.signedIn || session.hasSavedLogin {
                Menu {
                    Button("退出一卡通", role: .destructive) { session.signOut() }
                } label: {
                    Label("更多", systemImage: "ellipsis.circle")
                }
            }
        }
        .sheet(isPresented: $showLogin) {
            ContentSizedSheet {
                loginForm(compact: true)
                    .navigationTitle("重新登录一卡通")
                    .fiveEggsSheetTitle()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("取消") { showLogin = false }
                        }
                    }
            }
            #if os(macOS)
            .frame(width: 460)
            .presentationSizing(.fitted)
            #endif
        }
        .onAppear { session.open() }
        .onDisappear { session.leave() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && session.signedIn && !session.restoring { session.refresh() }
        }
        .navigationTitle("一卡通")
        .fiveEggsInlineTitle()
    }

    private var recoveryPrompt: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("一卡通登录已失效", systemImage: "person.crop.circle.badge.exclamationmark")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Button("重新登录") {
                    remember = session.hasSavedLogin
                    showLogin = true
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("campusCard.relogin")
            }
            if let notice = session.notice { Text(notice) }
            if session.summary.hasReadings { Text("下方为上次查询结果。") }
        }
        .font(.footnote)
        .padding(14)
        .background(.orange.opacity(0.12), in: .rect(cornerRadius: 18))
        .padding(.horizontal, 18)
        .padding(.top, 10)
    }

    private func loginForm(compact: Bool) -> some View {
        CampusCardNativeLoginView(account: session.account, onAuthenticated: { client, account, password in
            showLogin = false
            session.signIn(client, account: account, password: password, save: remember)
        }) { fields in
            CampusCardSignIn(fields: fields, remember: $remember, notice: compact ? nil : session.notice,
                             compact: compact)
        }
    }
}

private struct CampusCardSignIn: View {
    let fields: CampusCardNativeLoginView.Fields
    @Binding var remember: Bool
    let notice: String?
    let compact: Bool
    private enum Field { case account, password }
    @FocusState private var focus: Field?
    @State private var revealPassword = false
    private var signingIn: Bool { fields.busy && !fields.captcha.isEmpty }
    private var needsReload: Bool { !fields.busy && fields.captcha.isEmpty && (fields.image != nil || fields.message != nil) }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                if !compact {
                    VStack(spacing: 8) {
                        cardMark.padding(.bottom, 10)
                        Text("登录一卡通").font(.title2.bold())
                        Text("使用校园卡密码查询余额和宿舍电费")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)
                    .padding(.vertical, 12)
                }

                VStack(spacing: 12) {
                    LoginInputRow(systemImage: "person.fill", isFocused: focus == .account) {
                        TextField("学工号", text: fields.$account)
                            .focused($focus, equals: .account)
                            .submitLabel(.next)
                            .onSubmit { focus = .password }
                    }
                    LoginInputRow(systemImage: "lock.fill", isFocused: focus == .password) {
                        Group {
                            if revealPassword { TextField("6 位数字校园卡密码", text: fields.$password) }
                            else { SecureField("6 位数字校园卡密码", text: fields.$password) }
                        }
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                        .onChange(of: fields.password) { _, value in
                            let digits = CampusCardLogin.passwordInput(value)
                            if digits != value { fields.password = digits }
                        }
                        .focused($focus, equals: .password)
                        .submitLabel(.go)
                        .onSubmit { if fields.canSubmit { fields.submit() } }
                    } accessory: {
                        Button { revealPassword.toggle() } label: {
                            Image(systemName: revealPassword ? "eye" : "eye.slash")
                                .foregroundStyle(.secondary)
                                .frame(width: 44, height: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(revealPassword ? "隐藏密码" : "显示密码")
                    }
                    Toggle("保存密码并自动续登", isOn: $remember)
                        .font(.subheadline)
                        .padding(.horizontal, 4)
                        .accessibilityIdentifier("campusCard.remember")
                }
                .textFieldStyle(.plain)
                .fiveEggsNoCapitalization()
                .autocorrectionDisabled()
                .loginFormCard()
                .disabled(signingIn)

                if let notice {
                    Text(notice).font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if needsReload {
                    LearningSignInButton(title: "重试", issue: fields.message ?? String(localized: "登录准备失败，请重试"),
                                         action: fields.reload)
                } else {
                    LearningSignInButton(issue: fields.message, ready: fields.canSubmit,
                                         busy: signingIn, action: fields.submit)
                        .accessibilityIdentifier("campusCard.submit")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, compact ? 12 : 24)
            .frame(maxWidth: 460)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        #if !os(visionOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
        .background(AppPaletteBackground())
    }

    private var cardMark: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12)
                .fill(.mint.opacity(0.34))
                .rotationEffect(.degrees(-12)).offset(x: -6, y: -4)
            RoundedRectangle(cornerRadius: 12)
                .fill(LinearGradient(colors: [.mint, .teal, .blue], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    VStack(alignment: .leading) {
                        HStack {
                            Image(systemName: "graduationcap.fill")
                            Spacer()
                            Image(systemName: "wave.3.right").font(.caption2)
                        }
                        Spacer()
                        Capsule().frame(width: 38, height: 3)
                    }
                    .foregroundStyle(.white)
                    .padding(11)
                }
                .rotationEffect(.degrees(6))
                .shadow(color: .teal.opacity(0.2), radius: 8, y: 5)
        }
        .frame(width: 88, height: 56)
        .environment(\.dynamicTypeSize, .medium)
        .accessibilityHidden(true)
    }
}

struct CampusCardResult {
    struct Meter {
        var address: String?
        var quantity: Decimal?
        var price: Decimal?
        var balance: Decimal?
        var estimate: Decimal?
        var error: String?
        var loading = true
        var history: MeterHistory?
        var historicalSample: MeterSample? {
            guard !loading, error != nil, !hasReading else { return nil }
            return history?.samples.last
        }
        var hasReading: Bool { quantity != nil || balance != nil || estimate != nil || price != nil }
    }

    var card: Decimal?
    var fallback: Decimal?
    var cardError: String?
    var meters: [Meter] = [.init()]

    var displayedCard: Decimal? { card ?? fallback }
    var hasReadings: Bool { displayedCard != nil || meters.contains { !$0.loading && $0.error == nil } }
}

struct CampusCardSummary<Location: ElectricityChoice>: View {
    let result: CampusCardResult
    let selection: MeterSelection<Location>
    var expired = false
    var canEdit = true
    var saving = false
    var meterNotice: String?
    var isDemo = false
    var services: CampusCardSession?
    let load: (Location?) async throws -> [Location]
    let select: (MeterSelection<Location>, Location?) -> Void
    @Environment(\.appPalette) private var palette
    @State private var choosing = false
    private var hasDefault: Bool { selection.primary != nil || result.meters.first?.address != nil }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                balanceCard
                if let services { CardServiceLinks(session: services).disabled(expired).id(services.generation) }
                HStack {
                    Text("宿舍电费").font(.title3.bold())
                    Spacer()
                    if saving {
                        ProgressView("正在保存默认电表").controlSize(.small)
                    } else if !expired {
                        Button { choosing = true } label: {
                            Label(hasDefault ? "管理电表" : "选择电表", systemImage: "slider.horizontal.3")
                                .font(.subheadline.weight(.medium))
                        }
                        .buttonStyle(.borderless)
                        .disabled(!canEdit)
                        .accessibilityIdentifier("card.chooseRoom")
                    }
                }
                .padding(.horizontal, 4)
                .padding(.top, 10)
                if let meterNotice {
                    Text(meterNotice).font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(result.meters.indices, id: \.self) { index in
                    MeterCard(meter: result.meters[index], isDefault: index == 0 && hasDefault)
                        .id(result.meters[index].address)
                }
            }
            .padding(18)
            #if os(macOS)
            .desktopToolWidth()
            #else
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
            #endif
        }
        .background(AppPaletteBackground())
        .sheet(isPresented: $choosing) {
            ElectricityPicker(selection: selection, isDemo: isDemo, load: load) { meters, confirmed in
                choosing = false
                select(meters, confirmed)
            }
        }
        .onChange(of: selection.primary?.id) { choosing = false }
        .onChange(of: expired) { if expired { choosing = false } }
    }

    private var balanceGradient: LinearGradient {
        if palette == .single {
            return LinearGradient(colors: [Color(red: 0.02, green: 0.46, blue: 0.48),
                                           Color(red: 0.06, green: 0.29, blue: 0.53)],
                                  startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        let colors = palette.swatch
        // Keep the white balance on the contrast-adjusted side of the gradient.
        return LinearGradient(stops: [
            .init(color: palette.buttonFill, location: 0),
            .init(color: palette.buttonFill, location: 0.4),
            .init(color: colors.dark, location: 0.72),
            .init(color: colors.light, location: 1)
        ], startPoint: .leading, endPoint: .trailing)
    }

    private var balanceCard: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("校园卡余额", systemImage: "creditcard.fill").font(.headline)
            if result.displayedCard == nil, let cardError = result.cardError {
                Text(cardError)
            } else {
                Text(result.displayedCard?.formatted(.currency(code: "CNY")) ?? "—").rollingValue().maskCardBalanceInSwitcher()
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
            }
        }
        .foregroundStyle(.white)
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(balanceGradient)
        .clipShape(.rect(cornerRadius: 24))
    }
}

struct MeterStyle {
    let title: LocalizedStringKey
    let symbol: String
    let color: Color

    init(_ address: String?) {
        switch MeterKind(address) {
        case .airConditioner:
            (title, symbol, color) = ("空调", "snowflake", .cyan)
        case .lighting:
            (title, symbol, color) = ("照明", "lightbulb.fill", .orange)
        default:
            (title, symbol, color) = ("电表", "bolt.fill", .teal)
        }
    }
}

private struct MeterCard: View {
    let meter: CampusCardResult.Meter
    let isDefault: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let style = MeterStyle(meter.address)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: style.symbol)
                    .font(.title3.weight(.medium)).foregroundStyle(style.color)
                    .frame(width: 42, height: 42)
                    .background(style.color.opacity(0.14), in: .circle)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(style.title).font(.headline)
                        if isDefault { DefaultMeterBadge().accessibilityIdentifier("card.defaultBadge") }
                    }
                    if let address = meter.address {
                        Text(address).font(.subheadline).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("card.address")
                    }
                }
            }
            if let error = meter.error {
                Text(error).foregroundStyle(.secondary).font(.subheadline)
                if meter.hasReading {
                    Text("下方为上次查询结果。").font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let sample = meter.historicalSample {
                LabeledContent("历史读数") {
                    Text(sample.date, format: .dateTime.year().month().day().hour().minute())
                }
                .font(.subheadline).foregroundStyle(.secondary)
                .accessibilityIdentifier("card.history.timestamp")
                if let quantity = sample.quantity {
                    LabeledContent("剩余电量") { Text("\(quantity, format: .number) 度") }
                }
                if let balance = sample.balance {
                    LabeledContent(sample.measuredBalance == true ? LocalizedStringKey("电费余额") : LocalizedStringKey("电费余额（估算）")) {
                        Text(balance, format: .currency(code: "CNY"))
                    }
                }
            }
            if meter.error == nil || meter.hasReading {
                Divider()
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
                                                         : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
                layout {
                    metric("剩余电量", number: meter.quantity) { Text("\($0, format: .number) 度") }
                    metric(meter.balance == nil && meter.estimate != nil ? "电费余额（估算）" : "电费余额",
                           number: meter.balance ?? meter.estimate) { Text($0, format: .currency(code: "CNY")) }
                }
                LabeledContent("电价") {
                    reading(meter.price) { Text("\($0, format: .number) 元/度") }
                }
                .font(.footnote).foregroundStyle(.secondary)
            }
            if meter.error == nil || meter.hasReading || meter.historicalSample != nil {
                MeterStatistics(samples: meter.history?.samples ?? [], kind: MeterKind(meter.history?.meter.address ?? meter.address),
                                color: style.color, showsForecast: meter.error == nil)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.fiveEggsSecondarySystemGroupedBackground, in: .rect(cornerRadius: 22))
    }

    private func reading(_ number: Decimal?, format: (Decimal) -> Text) -> some View {
        (number.map(format) ?? (meter.loading ? Text("—") : Text("暂无数据")))
            .rollingValue()
    }

    private func metric(_ title: LocalizedStringKey, number: Decimal?, format: (Decimal) -> Text) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.footnote).foregroundStyle(.secondary)
            reading(number, format: format)
                .font(.system(.title3, design: .rounded, weight: .semibold))
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
