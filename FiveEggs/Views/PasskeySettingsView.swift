import SwiftUI
import LocalAuthentication
import WUSTFoundation

struct PasskeySettingsView: View {
    let studentID: String
    let campus: CampusSession?
    @Environment(ReviewDemoState.self) private var review: ReviewDemoState?
    @State private var configured = false
    @State private var mode: SchoolPasskey.Mode?
    @State private var label: String?
    @State private var operation: SchoolPasskeyOperation?
    @State private var issue: String?
    @State private var biometricEnabled = false
    @State private var verifyingBiometrics = false
    @State private var biometricTask: Task<Void, Never>?


    var body: some View {
        Form {
            Section {
                Label(configured ? (mode?.isSilent == true ? "已启用静默登录" : "已保存需要系统验证的密钥") : "本机尚未登记学校密钥",
                      systemImage: configured ? "checkmark.shield" : "key")
                Button(mode?.isSilent == true ? "重新登记静默密钥" : "登记静默登录密钥") {
                    operation = .register
                }
                if let label, configured {
                    LabeledContent("通行密钥名称", value: label)
                        .monospaced()
                        .textSelection(.enabled)
                }
                #if !os(macOS)
                if configured, mode?.isSilent == true {
                    Toggle(isOn: Binding(get: { biometricEnabled }, set: setBiometricLogin)) {
                        Label(LoginBiometrics.title, systemImage: LoginBiometrics.symbol)
                    }
                    .disabled(verifyingBiometrics)
                    if verifyingBiometrics {
                        HStack(spacing: 8) {
                            ProgressView()
                                .accessibilityHidden(true)
                            Text("正在验证身份…")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                #endif
                if review != nil {
                    NavigationLink("体验通行密钥登录") {
                        if let review { ReviewPasskeyLoginView(review: review) }
                    }
                }
                if configured {
                    TwoTapConfirmationButton("移除学校登录密钥", confirmation: "再次点击确认移除", role: .destructive,
                                             message: "将撤销学校设备登记，再清理本机登录密钥。") {
                        operation = .remove
                    }
                }
            } footer: {
                if SchoolPasskey.synchronizationEnabled(studentID: studentID) {
                    Text("新登记的静默密钥通过 iCloud 钥匙串同步。同一 Apple 账户的设备同步完成后可自动续登，每次设备重启后需先解锁一次。已有本机密钥需重新登记才能同步。")
                } else {
                    Text("当前账号的静默密钥仅在本机保存，每次设备重启后需先解锁一次。可在“iCloud 同步”中开启通行密钥同步。")
                }
            }
            if review != nil {
                Section { Text("演示操作仅改变本次演示状态，不登记或撤销学校密钥。") }
            }
            if let issue { Section { Text(issue).foregroundStyle(.secondary) } }
        }
        .fiveEggsSettingsForm()
        .navigationTitle("学校通行密钥")
        .onAppear { AppDebug.log("screen.open 学校通行密钥") }
        .fiveEggsInlineTitle()
        .task { load() }
        .onDisappear { biometricTask?.cancel() }
        .sheet(item: $operation, onDismiss: load) { operation in
            if let review {
                ReviewSecurityVerificationView(review: review,
                                               purpose: operation == .remove ? String(localized: "移除演示密钥") : String(localized: "登记演示密钥"),
                                               removing: operation == .remove) {
                    if operation == .remove { review.removePasskey() }
                    else { review.passkeyConfigured = true }
                }
            } else {
                PasskeyRegistrationView(studentID: studentID, campus: campus, mode: .synchronizedSilent, operation: operation)
            }
        }

    }

    private func setBiometricLogin(_ enabled: Bool) {
        guard !verifyingBiometrics else { return }
        guard enabled else {
            biometricEnabled = false
            if let review { review.biometricEnabled = false }
            else { LoginBiometrics.setEnabled(false, for: studentID) }
            return
        }
        verifyingBiometrics = true
        issue = nil
        biometricTask = Task { @MainActor in
            let context = LAContext()
            defer { context.invalidate(); verifyingBiometrics = false }
            context.localizedFallbackTitle = ""
            guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else {
                issue = String(localized: "设备生物识别暂不可用，请先在系统设置中配置。")
                return
            }
            do {
                guard try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                                                       localizedReason: String(localized: "验证身份以启用生物识别登录")) else { return }
                try Task.checkCancellation()
                if let review {
                    guard review.passkeyConfigured else { return }
                    review.biometricEnabled = true
                } else {
                    guard (try? SchoolPasskey.silentBinding(studentID: studentID)) != nil else { return }
                    LoginBiometrics.setEnabled(true, for: studentID)
                }
                biometricEnabled = true
            } catch is CancellationError {
            } catch let error as LAError where [.userCancel, .appCancel, .systemCancel].contains(error.code) {
            } catch {
                issue = String(localized: "生物识别验证未通过，尚未启用。")
            }
        }
    }

    private func load() {
        if let review {
            configured = review.passkeyConfigured
            mode = configured ? .silentExperiment : nil
            label = configured ? "FiveEggs DEMO01" : nil
            biometricEnabled = review.biometricEnabled
            issue = nil
            return
        }
        do {
            configured = try SchoolPasskey.binding(studentID: studentID) != nil
            mode = try SchoolPasskey.mode(studentID: studentID)
            label = try SchoolPasskey.label(studentID: studentID)
            biometricEnabled = configured && mode?.isSilent == true && LoginBiometrics.isEnabled(for: studentID)
            issue = nil
        } catch { issue = String(localized: "无法读取本机密钥关联，请重试。") }
    }
}
