import ImageIO
import OSLog
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import WUSTFoundation

/// Secondary verification sheet: OTP (local token / six digits), SMS or Enterprise WeChat code,
/// method switching, and the OTP binding / recovery flow. All driven on the same client.
struct SecondaryVerificationView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State var model: SecondaryVerificationModel
    private var tokenPrompt: OTPActionPrompt

    init(model: SecondaryVerificationModel) {
        _model = State(initialValue: model)
        tokenPrompt = OTPActionPrompt(account: model.account)
    }

    @State private var deletionAuthFailed = false

    @FocusState private var focused: Field?
    private enum Field: Hashable { case code, bindingCode, pastedLink }
    @State private var code = ""
    @State private var bindingCode = ""
    @State private var pastedLink = ""
    @State private var showsLinkEntry = false
    /// The user must explicitly confirm the token is saved in the authenticator before the
    /// confirm button unlocks; the QR alone only *shows* the secret.
    @State private var confirmsTokenSaved = false
    @State private var showsShareSheet = false
    #if os(macOS)
    @State private var showsImageImporter = false
    #else
    @State private var photo: PhotosPickerItem?
    #endif

    private let logger = Logger(subsystem: "top.listfx.FiveEggs", category: "Login")

    var body: some View {
        ContentSizedSheet {
            ScrollView {
                VStack(spacing: 20) {
                    header
                    if let failure = model.automaticRecoveryFailure {
                        Text(failure.displayMessage)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    switch model.stage {
                    case .verify: verifySection
                    case .bindToken: bindTokenSection
                    }
                    if let error = model.error { errorBanner(error) }
                    footer
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 24)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            #if !os(visionOS)
            .scrollDismissesKeyboard(.interactively)
            #endif
            .background(AppPaletteBackground())
            .navigationTitle(model.stage == .bindToken ? "绑定安全令牌" : "二次验证")
            .fiveEggsInlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if model.source != .settings, model.stage == .bindToken,
                       model.bindingQRCode == nil, model.importedTokenLabel == nil {
                        Button("返回") { model.backToMethods() }
                            .disabled(model.isBusy)
                    } else {
                        Button("取消") { model.cancel() }
                            .disabled(model.isBusy)
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 620, minHeight: 420, idealHeight: 540)
        #elseif os(visionOS)
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
        #endif
        .interactiveDismissDisabled(model.isBusy || model.stage == .bindToken)
        .alert(OTPActionPrompt.failure, isPresented: $deletionAuthFailed) {}
        .task { await model.start() }
        .onDisappear {
            tokenPrompt.cancel()
            // Dismissal is a cancel only while the flow is still live. A verified model is already
            // terminal (`isActive == false`), so a successful completion is never mistaken for one.
            if model.isActive { model.cancel() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { tokenPrompt.cancel() }
        }
        .onChange(of: model.method) { _, _ in
            // A code typed for one method must not be submitted under another.
            code = ""
            focused = nil
        }
        .onChange(of: model.stage) { _, stage in
            code = ""
            bindingCode = ""
            confirmsTokenSaved = false
            if stage == .bindToken { focused = .bindingCode }
            else { focused = nil }
        }
        // Deliberately not cancelled on background: the user must switch to the authenticator,
        // WeCom or Messages to read the code, which backgrounds the app on iOS.
        .animation(reduceMotion ? nil : .snappy, value: model.stage)
        .animation(reduceMotion ? nil : .snappy, value: model.method)
        #if !os(visionOS)
        .sensoryFeedback(.error, trigger: model.error) { _, newValue in newValue != nil }
        #endif
        #if !os(macOS)
        .onChange(of: photo) { _, next in
            guard let next else { return }
            Task {
                if let data = try? await next.loadTransferable(type: Data.self) {
                    await model.importExistingToken(.qrImage(data))
                } else {
                    model.reportImageFailure()
                }
                photo = nil
            }
        }
        #endif
        #if os(macOS)
        .fileImporter(isPresented: $showsImageImporter, allowedContentTypes: [.image]) { result in
            switch result {
            case .success(let url):
                Task {
                    let securing = url.startAccessingSecurityScopedResource()
                    defer { if securing { url.stopAccessingSecurityScopedResource() } }
                    if let data = try? Data(contentsOf: url) {
                        await model.importExistingToken(.qrImage(data))
                    } else {
                        model.reportImageFailure()
                    }
                }
            case .failure: model.reportImageFailure()
            }
        }
        #endif
    }

    // MARK: - Sections

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: model.stage == .bindToken ? "key.horizontal.fill" : "shield.lefthalf.filled")
                .font(.title2)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(model.stage == .bindToken ? "绑定安全令牌" : "学校要求完成二次验证")
                    .font(.headline)
                Text(model.stage == .bindToken
                     ? "验证器中的令牌用于校外登录二次验证，仅保存在本机钥匙串。"
                     : "这是学校统一身份认证的正常步骤，账号密码已通过验证。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var methodPicker: some View {
        VerificationMethodSelector(options: model.availableMethods.map {
            VerificationMethodOption(value: $0, title: $0.title, symbol: $0.systemImage)
        }, selection: Binding(
            get: { model.method }, set: { model.select($0) }
        ))
        .disabled(model.isBusy)
    }

    private var verifySection: some View {
        VStack(spacing: 12) {
            methodPicker
                .padding(.bottom, 4)
            VStack(spacing: 12) {
                switch model.method {
                case .otp: otpFields
                case .sms, .weCom: codeFields
                }
            }
            .padding(16)
            .background(Color.fiveEggsSecondarySystemGroupedBackground,
                        in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }

    @ViewBuilder
    private var otpFields: some View {
        VStack(spacing: 12) {
            if model.hasLocalToken {
                HStack {
                    Label {
                        Text(String(localized: "本机已保存安全令牌") + (model.accountLabel.map { " \($0)" } ?? ""))
                    } icon: {
                        Image(systemName: "checkmark.shield.fill").foregroundStyle(.tint)
                    }
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    TwoTapConfirmationButton("删除", confirmation: "再次点击删除", role: .destructive,
                                             message: tokenPrompt.message) {
                        Task {
                            do {
                                guard try await tokenPrompt.authorizeDeletion() else { return }
                                await model.deleteLocalToken()
                            } catch {
                                deletionAuthFailed = true
                            }
                        }
                    }
                        .font(.footnote).disabled(model.isBusy)
                }
                primaryButton("使用本机令牌验证", isLoading: model.isBusy) {
                    focused = nil
                    Task { await model.verifyWithLocalToken() }
                }
                Divider()
                Text("或输入验证器当前显示的 6 位口令")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Label("本机没有该账号的安全令牌", systemImage: "key.slash")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Manual six-digit entry works with any authenticator; no stored secret needed and
            // nothing is persisted.
            manualOTPFields

            HStack(spacing: 12) {
                Button("绑定或找回") { model.beginBinding() }
                Spacer(minLength: 0)
                Button("导入已有令牌") {
                    showsLinkEntry = true
                    focused = .pastedLink
                }
            }
            .font(.footnote)
            .disabled(model.isBusy)
        }
    }

    private var manualOTPFields: some View {
        HStack(spacing: 12) {
            VerificationInputRow(systemImage: "key.horizontal", isFocused: focused == .code) {
                TextField("验证器当前 6 位口令", text: codeBinding)
                    #if !os(macOS)
                    .keyboardType(.numberPad)
                    #endif
                    .textContentType(.oneTimeCode)
                    .focused($focused, equals: .code)
                    .onSubmit { submitCode() }
            }
            primaryButton("验证", isActive: code.count == 6) {
                focused = nil
                Task { await model.verify(code: code) }
            }
        }
    }

    @ViewBuilder
    private var codeFields: some View {
        Text(hint)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        VerificationCodeEntry(title: "6 位验证码", code: codeBinding) {
            sendCodeButton.frame(maxWidth: 120)
        }
        .keyframeAnimator(initialValue: CGFloat.zero, trigger: model.error) { [reduceMotion] row, offset in
            row.offset(x: reduceMotion ? 0 : offset)
        } keyframes: { _ in
            LinearKeyframe(-16, duration: 0.05); LinearKeyframe(16, duration: 0.08)
            LinearKeyframe(-10, duration: 0.07); LinearKeyframe(10, duration: 0.07)
            LinearKeyframe(0, duration: 0.06)
        }
        HStack(spacing: 12) {
            Text("点击获取后才会发送验证码")
                .font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            primaryButton("验证", isActive: canSubmitCode) {
                focused = nil
                Task { await model.verify(code: code) }
            }
            .frame(maxWidth: 120)
        }
    }

    private var hint: String {
        if model.cooldown(for: model.method) > 0 || model.readiness(for: model.method) == .sent {
            return model.method == .sms
                ? (model.destinationHint.map { String(localized: "短信已发送到 \($0)") } ?? String(localized: "短信已发送到学校预留的手机号"))
                : String(localized: "验证码已发送到学校企业微信")
        }
        return model.method == .sms
            ? (model.destinationHint.map { String(localized: "短信将发送到 \($0)") } ?? String(localized: "短信将发送到学校预留的手机号"))
            : String(localized: "验证码将发送到学校企业微信")
    }

    /// SMS / WeCom codes may only be submitted after that method's send was confirmed.
    private var canSubmitCode: Bool {
        !model.isBusy && code.count == 6 && (model.method == .otp || model.readiness(for: model.method) == .sent)
    }

    private var sendCodeButton: some View {
        Button {
            Task { await model.sendCode() }
        } label: {
            Group {
                if model.isBusy { ProgressView().controlSize(.small) }
                else if model.cooldown(for: model.method) > 0 {
                    Text("\(model.cooldown(for: model.method))s")
                        .monospacedDigit()
                        .contentTransition(.numericText(countsDown: true))
                } else {
                    Text(model.method == .sms ? "获取短信" : "获取企微验证码")
                }
            }
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 52)
        }
        .buttonStyle(.bordered)
        .disabled(model.isBusy || model.cooldown(for: model.method) > 0)
        .animation(reduceMotion ? nil : .snappy, value: model.cooldown(for: model.method))
    }

    @ViewBuilder
    private var bindTokenSection: some View {
        if model.bindingQRCode != nil || model.importedTokenLabel != nil {
            tokenConfirmationCard
        } else {
            bindingRequestCard
        }
    }

    /// Token read (from the school's QR or an import). The user must confirm it is saved before
    /// the six digits can be submitted; nothing is persisted until both checks pass.
    private var tokenConfirmationCard: some View {
        VStack(spacing: 14) {
            if let qr = model.bindingQRCode {
                if let image = qrImage(qr) {
                    image
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 200, height: 200)
                        .accessibilityLabel("学校签发的安全令牌二维码")
                        .privacySensitive()
                } else {
                    // WF returns raw JPEG bytes; if they cannot be decoded the token is NOT usable
                    // from this screen, so say so rather than pretending it was read.
                    Label("学校返回的二维码无法显示，请返回后重试。", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
                Text("请先把这条令牌保存到验证器")
                    .font(.subheadline.weight(.semibold))
                if model.passwordAppURL != nil {
                    // Preferred path: hand the token to the system Passwords app by link, so the
                    // user can save it on this device without scanning the QR. Nothing is saved
                    // until the user confirms in that app.
                    primaryButton("保存到密码 App") { saveToPasswordsApp() }
                    Text("会打开系统「密码」App 添加验证码，保存后回到这里继续。")                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            } else {
                Label("已读取令牌：\(model.importedTokenLabel ?? "")", systemImage: "key.horizontal")
                    .font(.subheadline.weight(.medium))
            }
            Text("本地和学校都校验通过后才会保存到本机钥匙串。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Toggle(isOn: $confirmsTokenSaved) {
                Text("我已在验证器中保存这条令牌")
            }
            .font(.subheadline)
            .disabled(model.isBusy)
            .onChange(of: confirmsTokenSaved) { _, saved in
                if saved { model.clearBindingQRCode() }
            }
            HStack(spacing: 12) {
                VerificationInputRow(systemImage: "key.horizontal", isFocused: focused == .code) {
                    TextField("验证器当前 6 位口令", text: codeBinding)
                        #if !os(macOS)
                        .keyboardType(.numberPad)
                        #endif
                        .textContentType(.oneTimeCode)
                        .focused($focused, equals: .code)
                        .onSubmit { submitCode() }
                }
                primaryButton("确认并继续登录", isActive: code.count == 6 && confirmsTokenSaved) {
                    focused = nil
                    Task { await model.confirmImportedToken(code: code) }
                }
            }
            Button("放弃这条令牌") { Task { await model.discardImportedToken() } }
                .font(.footnote)
                .disabled(model.isBusy)
        }
        .padding(16)
        .background(
            Color.fiveEggsSecondarySystemGroupedBackground,
            in: RoundedRectangle(cornerRadius: 30, style: .continuous)
        )
    }

    private func bindingMethodOptions(_ options: SecondaryVerificationModel.BindingOptions) -> [VerificationMethodOption<AuthServerReAuthService.OTPVerificationChannel>] {
        var result: [VerificationMethodOption<AuthServerReAuthService.OTPVerificationChannel>] = []
        if options.emailAvailable { result.append(.init(value: .email, title: "邮箱验证码", symbol: "envelope")) }
        if options.phoneAvailable { result.append(.init(value: .phone, title: "短信验证码", symbol: "message")) }
        return result
    }

    /// Requests the binding code and then the QR. Back is always available here.
    private var bindingRequestCard: some View {
        VStack(spacing: 12) {
            Text("学校会向你预留的手机或邮箱发送一条验证码，用于确认是你本人。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let options = model.bindingOptions {
                VerificationMethodSelector(options: bindingMethodOptions(options), selection: Binding(
                    get: { model.bindingChannel }, set: {
                        model.selectBindingChannel($0)
                        bindingCode = ""
                    }
                ))
                .disabled(model.isBusy)
                Text(model.bindingChannel == .email ? options.maskedEmail ?? String(localized: "学校预留邮箱") : options.maskedPhone ?? String(localized: "学校预留手机号"))
                    .font(.footnote).foregroundStyle(.secondary).privacySensitive()
            }
            VerificationCodeEntry(title: "绑定验证码", code: bindingCodeBinding) {
                Button {
                    focused = nil
                    Task { await model.sendBindingCode() }
                } label: {
                    Group {
                        if model.isBusy { ProgressView().controlSize(.small) }
                        else if model.bindingCooldown > 0 {
                            Text("\(model.bindingCooldown)s").monospacedDigit()
                        } else {
                            Text("发送验证码")
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(minWidth: 84, minHeight: 52)
                }
                .buttonStyle(.bordered)
                .disabled(model.isBusy || model.bindingCooldown > 0 || model.bindingOptions == nil)
            }
            primaryButton("下一步：显示绑定二维码", isActive: !bindingCode.isEmpty && model.bindingOptions != nil) {
                focused = nil
                Task { await model.fetchBindingQRCode(code: bindingCode) }
            }
            Button("我已有令牌，粘贴链接或扫码导入") { showsLinkEntry = true; focused = .pastedLink }
                .font(.footnote)
                .disabled(model.isBusy)
        }
        .padding(16)
        .background(
            Color.fiveEggsSecondarySystemGroupedBackground,
            in: RoundedRectangle(cornerRadius: 30, style: .continuous)
        )
    }

    @ViewBuilder
    private var footer: some View {
        if showsLinkEntry {
            VStack(spacing: 12) {
                VerificationInputRow(systemImage: "link", isFocused: focused == .pastedLink) {
                    TextField("otpauth:// 链接", text: $pastedLink)
                        .fiveEggsNoCapitalization()
                        .autocorrectionDisabled()
                        .focused($focused, equals: .pastedLink)
                        .onSubmit { importPasted() }
                        .privacySensitive()
                }
                HStack(spacing: 12) {
                    #if os(macOS)
                    Button("选择二维码图片…") { showsImageImporter = true }
                    #else
                    PhotosPicker(selection: $photo, matching: .images) {
                        Label("从相册选二维码", systemImage: "photo.on.rectangle")
                    }
                    #endif
                    Button("导入链接") { importPasted() }
                        .disabled(pastedLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.isBusy)
                }
                .font(.subheadline)
                .disabled(model.isBusy)
            }
            .padding(16)
            .background(
                Color.fiveEggsSecondarySystemGroupedBackground,
                in: RoundedRectangle(cornerRadius: 30, style: .continuous)
            )
        }
    }

    // MARK: - Shared components

    private func submitCode() {
        switch model.stage {
        case .verify:
            guard canSubmitCode else { return }
            Task { await model.verify(code: code) }
        case .bindToken:
            guard !model.isBusy, confirmsTokenSaved, code.count == 6 else { return }
            Task { await model.confirmImportedToken(code: code) }
        }
    }

    private var codeBinding: Binding<String> {
        Binding(get: { code }, set: { code = SecondaryVerificationModel.digits($0) })
    }

    private var bindingCodeBinding: Binding<String> {
        Binding(get: { bindingCode }, set: { bindingCode = SecondaryVerificationModel.digits($0) })
    }

    /// WF's `fetchOTPBindingQRCode` already strips the `data:` header and base64-decodes, so
    /// this is raw image data and is decoded as-is. A failure yields nil (shown as an error).
    private func qrImage(_ data: Data) -> Image? {
        CGImageSourceCreateWithData(data as CFData, nil)
            .flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
            .map { Image(decorative: $0, scale: 1) }
    }

    private func importPasted() {
        guard !pastedLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let text = pastedLink
        pastedLink = ""
        // Once a token is read the confirmation card replaces the request card; close the
        // link entry so its field does not linger below the confirmation.
        showsLinkEntry = false
        focused = nil
        Task {
            await model.importExistingToken(.uri(text))
            // A rejected link re-opens the field (with the error above) so the user can retry.
            if model.importedTokenLabel == nil { showsLinkEntry = true }
        }
    }

    /// Opens the system Passwords app with the token prefilled. The user saves it there; this
    /// sheet stays as is, and the flow continues with the six digits once they come back.
    private func saveToPasswordsApp() {
        guard let url = model.passwordAppURL else { return }
        openURL(url)
    }

    private func primaryButton(_ title: LocalizedStringKey, isActive: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if model.isBusy { ProgressView().tint(.white) }
                Text(title)
            }
        }
        .buttonStyle(SecondaryVerificationButtonStyle(isLoading: model.isBusy, isActive: isActive && !model.isBusy))
        .disabled(!isActive || model.isBusy)
    }

    private func primaryButton(_ title: LocalizedStringKey, isLoading: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if isLoading { ProgressView().tint(.white) }
                Text(title)
            }
        }
        .buttonStyle(SecondaryVerificationButtonStyle(isLoading: isLoading, isActive: !isLoading))
        .disabled(isLoading)
    }

    private func errorBanner(_ message: LocalizedStringKey) -> some View {
        Label(message, systemImage: "exclamationmark.circle.fill")
            .font(.footnote.weight(.medium))
            .foregroundStyle(.red)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .transition(.move(edge: .top).combined(with: .opacity))
            .accessibilityAddTraits(.updatesFrequently)
    }
}

// MARK: - Components

/// Same visual language as the login form's input rows.
private struct VerificationInputRow<Field: View>: View {
    @ScaledMetric(relativeTo: .body) private var iconWidth: CGFloat = 22
    let systemImage: String
    let isFocused: Bool
    @ViewBuilder let field: () -> Field

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.body.weight(.medium))
                .foregroundStyle(isFocused ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: iconWidth)
                .accessibilityHidden(true)
            field()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 56)
        .background(Color.fiveEggsTertiarySystemFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(.tint, lineWidth: 1.5)
                .animation(.easeOut(duration: 0.18)) { $0.opacity(isFocused ? 1 : 0) }
        }
        .geometryGroup()
    }
}

private struct SecondaryVerificationButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appPalette) private var palette
    let isLoading: Bool
    let isActive: Bool

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background { shape.fill(palette.buttonFill) }
            .opacity(isActive ? 1 : 0.45)
            .animation(.snappy(duration: 0.2)) { $0.scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1) }
            .geometryGroup()
    }
}
