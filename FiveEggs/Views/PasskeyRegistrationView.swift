import SwiftData
import SwiftUI
import WUSTFoundation

enum SchoolPasskeyOperation: String, Identifiable {
    case register, remove
    var id: Self { self }
}

struct PasskeyRegistrationView: View {
    let studentID: String
    let mode: SchoolPasskey.Mode
    let operationKind: SchoolPasskeyOperation
    private var removing: Bool { operationKind == .remove }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @State private var stage = PasskeyRegistrationStage.account
    @State private var busy = true
    @State private var active = true
    @State private var needsPassword = false
    @State private var password = ""
    @State private var credential: String?
    @State private var issue: String?
    @State private var completionUncertain = false
    @State private var removalConfirmed = false
    @State private var completedCredentialID: Data?
    @State private var completedLabel: String?
    @State private var completedBinding: AuthServerPasskeyBinding?
    @State private var client: WUSTLoginClient?
    @State private var registration: AuthServerPasskeyRegistration?
    @State private var authenticator: LocalPasskeyAuthenticator
    @State private var loginVerification: SecondaryVerificationModel?
    @State private var registrationPrompt: PasskeyRegistrationPrompt?
    @State private var operation: Task<Void, Never>?

    init(studentID: String, mode: SchoolPasskey.Mode = .synchronizedSilent, operation: SchoolPasskeyOperation) {
        self.studentID = studentID
        self.mode = mode
        self.operationKind = operation
        _authenticator = State(initialValue: LocalPasskeyAuthenticator(verificationMode: mode.verificationMode,
            synchronizesCredentials: SchoolPasskey.synchronizationEnabled(studentID: studentID)))
    }

    var body: some View {
        ContentSizedSheet {
            Form {
                Section {
                    PasskeyRegistrationProgress(stage: stage, isBusy: busy, removing: removing)
                } footer: {
                    Text(removing ? "App 会登录学校并移除当前登记密钥，成功后清除本机密钥。验证码仅在点击获取后发送。" : mode.isSilent
                         ? "App 会完成学校登录和静默密钥登记。短信或邮箱验证码仅在你点击获取后发送。"
                         : "App 会自动完成学校登录和设备登记。请在系统提示时验证身份。")
                }
                if needsPassword {
                    Section {
                        SecureField("学校统一认证密码", text: $password)
                            .textContentType(.password).privacySensitive().disabled(busy)
                    } footer: {
                        Text("本机没有可用的账号密码，请输入当前学校密码继续。")
                    }
                }
                if let issue { Section { Text(issue).foregroundStyle(.secondary) } }
                if !busy, loginVerification == nil, registrationPrompt == nil, !completionUncertain {
                    Section {
                        Button(completedBinding == nil ? "重试" : "重试保存") {
                            operation = Task { await retry() }
                        }
                        .disabled(needsPassword && password.isEmpty)
                    }
                }
            }
            .fiveEggsSettingsForm()
            .navigationTitle(removing ? "移除学校登录密钥" : mode.isSilent ? "登记静默登录密钥" : "登记学校密钥")
            .fiveEggsSheetTitle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 360)
        #endif
        .task { await signIn() }
        .onDisappear {
            active = false
            credential = nil
            password = ""
            operation?.cancel()
            loginVerification?.terminateNow()
            let flow = registration
            let candidate = client
            Task {
                await flow?.cancel()
                try? await candidate?.logout()
            }
        }
        .sheet(item: $loginVerification) { SecondaryVerificationView(model: $0) }
        .sheet(item: $registrationPrompt, onDismiss: {
            if stage != .completed, !busy, issue == nil { issue = String(localized: "已取消密钥身份验证，可重试。") }
        }) { prompt in
            PasskeyRegistrationVerificationView(challenge: prompt.challenge, savedPassword: credential, removing: removing,
                sendCode: { method in
                    guard let registration else { throw PasskeyRegistrationError.verificationNotPending }
                    return try await registration.sendVerificationCode(method: method, challengeID: prompt.id)
                }, loadPasswordCaptcha: {
                    guard let registration else { throw PasskeyRegistrationError.verificationNotPending }
                    return try await registration.fetchPasswordCaptcha(challengeID: prompt.id)
                }, submit: { method, code, password in
                    guard let registration else { throw PasskeyRegistrationError.verificationNotPending }
                    busy = true
                    do {
                        try await registration.submitVerification(method: method, code: code, password: password,
                                                                  challengeID: prompt.id)
                        // The code has been accepted. Subsequent device-operation failures belong
                        // on the progress page, not in the verification form.
                        registrationPrompt = nil
                        operation = Task {
                            defer { busy = false }
                            do { try await registerDevice() }
                            catch is CancellationError {}
                            catch { record(error) }
                        }
                    } catch {
                        busy = false
                        if error is CancellationError { throw error }
                        record(error)
                        throw error
                    }
                }, onCancel: { registrationPrompt = nil })
        }
    }

    private func retry() async {
        guard active else { return }
        issue = nil
        if removalConfirmed {
            do { try finishRemoval() } catch { record(error) }
        } else if completedBinding != nil {
            do { try saveBinding() } catch { record(error) }
        } else if registration != nil {
            busy = true
            defer { busy = false }
            do { try await registerDevice() }
            catch is CancellationError {}
            catch { record(error) }
        } else { await signIn() }
    }

    private func signIn() async {
        AppDebug.log("passkey.registration signIn")
        guard active else { return }
        busy = true
        stage = .account
        issue = nil
        defer { busy = false; password = "" }
        do {
            if needsPassword { credential = password }
            else if credential == nil { credential = try WUSTAccount.savedPassword(studentID: studentID, in: modelContext) }
            guard let credential, !credential.isEmpty else { needsPassword = true; return }
            if let client { try await client.logout() }
            let candidate = try makeCampusLoginClient(username: studentID)
            client = candidate
            do {
                // This login automatically submits confirmed local TOTP before asking for input.
                guard (try await candidate.loginWithAuthServer(password: credential)).isSignedIn else {
                    throw WUSTLoginClientError.notAuthenticated
                }
                try await beginRegistration(using: candidate)
            } catch {
                try Task.checkCancellation()
                guard active else { throw CancellationError() }
                if let challenge = await candidate.pendingReAuthChallenge {
                    loginVerification = SecondaryVerificationModel(client: candidate, challenge: challenge,
                        source: .login, account: studentID) {
                        loginVerification = nil
                        operation = Task {
                            busy = true
                            defer { busy = false }
                            do { try await beginRegistration(using: candidate) }
                            catch is CancellationError {}
                            catch { record(error) }
                        }
                    } onCancelled: {
                        loginVerification = nil
                        issue = String(localized: "已取消学校登录验证，可重试。")
                    }
                } else { throw error }
            }
        } catch is CancellationError {}
        catch AuthServerCredentialError.invalidCredentials {
            credential = nil
            needsPassword = true
            issue = String(localized: "保存的密码未通过学校验证，请输入当前密码后重试。")
        } catch { record(error) }
    }

    /// Set while a re-registration first revokes the binding this device saved earlier, so the
    /// school's list does not keep an orphan the app can no longer name.
    @State private var revokingPrevious = false

    private func beginRegistration(using client: WUSTLoginClient) async throws {
        try await CampusAuthentication.checkTeachingAccountIfAvailable(using: client, studentID: studentID)
        try Task.checkCancellation()
        guard active else { throw CancellationError() }
        stage = .device
        let deviceName = "FiveEggs"
        if removing {
            registration = try await client.makePasskeyRemoval(applicationName: "FiveEggs")
        } else {
            // Re-registering replaces the one binding this app stores. Revoke it on the school
            // side first; otherwise its device row outlives the local record and cannot be removed.
            if let previous = try SchoolPasskey.binding(studentID: studentID) {
                revokingPrevious = true
                let removal = try await client.makePasskeyRemoval(applicationName: "FiveEggs")
                registration = removal
                switch try await removal.remove(binding: previous) {
                case .verificationRequired(let challenge):
                    registration = removal
                    registrationPrompt = PasskeyRegistrationPrompt(challenge: challenge)
                    return
                case .removed:
                    try await finishRevokingPrevious()
                }
            }
            revokingPrevious = false
            registration = try await client.makePasskeyRegistration(deviceName: deviceName, applicationName: "FiveEggs")
        }
        needsPassword = false
        try await registerDevice()
    }

    /// Called after the school confirmed revocation of the previous binding. Clears the old
    /// local credential only (the new one is not created yet), then continues to registration.
    private func finishRevokingPrevious() async throws {
        guard let registration else { throw CancellationError() }
        await registration.cancel()
        self.registration = nil
        try SchoolPasskey.removeLocalCredential(studentID: studentID)
        AppDebug.log("passkey.removed")
    }

    private func registerDevice() async throws {
        guard active, let registration else { throw CancellationError() }
        if revokingPrevious {
            guard let binding = try SchoolPasskey.binding(studentID: studentID) else {
                throw PasskeyRegistrationError.invalidInput
            }
            switch try await registration.remove(binding: binding) {
            case .verificationRequired(let challenge):
                registrationPrompt = PasskeyRegistrationPrompt(challenge: challenge)
            case .removed:
                try await finishRevokingPrevious()
                revokingPrevious = false
                // The old row is gone; start the new registration on a fresh flow.
                guard let client else { throw CancellationError() }
                try await beginRegistration(using: client)
            }
            return
        }
        stage = .device
        if removing {
            guard let binding = try SchoolPasskey.binding(studentID: studentID) else {
                throw PasskeyRegistrationError.invalidInput
            }
            switch try await registration.remove(binding: binding) {
            case .verificationRequired(let challenge):
                registrationPrompt = PasskeyRegistrationPrompt(challenge: challenge)
            case .removed:
                // Preserve local material until the school confirms revocation.
                removalConfirmed = true
                try finishRemoval()
            }
            return
        }
        let outcome = try await registration.register(using: authenticator)
        try Task.checkCancellation()
        guard active else { throw CancellationError() }
        switch outcome {
        case .verificationRequired(let challenge):
            registrationPrompt = PasskeyRegistrationPrompt(challenge: challenge)
        case .registered(let result):
            // The server accepted the credential. Persist before dismissing a challenge sheet,
            // whose disappearance cancels its task; a save retry must never enroll another key.
            completedBinding = result.binding
            completedCredentialID = result.credentialID
            completedLabel = result.label
            registrationPrompt = nil
            try saveBinding()
        }
    }

    private func finishRemoval() throws {
        stage = .confirmation
        try SchoolPasskey.removeLocalCredential(studentID: studentID)
        stage = .completed
        registrationPrompt = nil
        dismiss()
    }

    private func saveBinding() throws {
        guard active, let completedBinding else { return }
        stage = .confirmation
        try SchoolPasskey.save(completedBinding, studentID: studentID, mode: mode, credentialID: completedCredentialID, label: completedLabel)
        AppDebug.log("passkey.saved")
        credential = nil
        stage = .completed
        dismiss()
    }

    private func record(_ error: Error) {
        AppDebug.log("passkey.failed type=\(type(of: error)) code=\((error as NSError).code)")
        guard active else { return }
        issue = campusErrorMessage(error)
        if let error = error as? PasskeyRegistrationError {
            switch error {
            case .completionUncertain:
                completionUncertain = true
                registrationPrompt = nil
            case .authenticationRequired:
                let previous = registration
                registration = nil
                registrationPrompt = nil
                stage = .account
                Task { await previous?.cancel() }
            default: break
            }
        }
    }
}
