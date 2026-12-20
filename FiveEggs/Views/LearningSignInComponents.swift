import SwiftUI

struct LearningSignInSheet<Content: View>: View {
    let onCancel: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        NavigationStack {
            ScrollView {
                content()
                    .padding(16)
                    .frame(maxWidth: 440)
                    .frame(maxWidth: .infinity)
            }
            #if !os(visionOS)
            .scrollDismissesKeyboard(.interactively)
            #endif
            .scrollBounceBehavior(.basedOnSize)
            .background(AppPaletteBackground())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: onCancel) }
            }
        }
        #if os(macOS)
        .frame(width: 460, height: 500)
        #endif
    }
}

struct LearningSignInCard<Content: View>: View {
    let title: LocalizedStringKey
    var detail: LocalizedStringKey? = nil
    var busy = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 16) {
            if let detail { Text(detail).font(.footnote).foregroundStyle(.secondary) }
            content()
        }
        .navigationTitle(Text(title))
        .fiveEggsInlineTitle()
        .textFieldStyle(.plain)
        .disabled(busy)
    }
}

struct LearningCredentials: View {
    let accountLabel: LocalizedStringKey
    let detail: LocalizedStringKey
    @Binding var account: String
    @Binding var password: String
    @Binding var automaticLogin: Bool
    var accountLocked = false
    var submit: () -> Void = {}

    private enum Field { case account, password }
    @FocusState private var focus: Field?
    @State private var showsPassword = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 12) {
                LoginInputRow(systemImage: "person.fill", isFocused: focus == .account) {
                    TextField(accountLabel, text: $account)
                        .accessibilityLabel(Text(accountLabel))
                        .textContentType(.username)
                        .fiveEggsNoCapitalization()
                        .autocorrectionDisabled()
                        .submitLabel(.next)
                        .focused($focus, equals: .account)
                        .onSubmit { focus = .password }
                        .disabled(accountLocked)
                }
                LoginInputRow(systemImage: "lock.fill", isFocused: focus == .password) {
                    Group {
                        if showsPassword {
                            TextField("密码", text: $password)
                                .fiveEggsNoCapitalization()
                                .autocorrectionDisabled()
                        } else {
                            SecureField(LocalizedStringResource("密码"), text: $password)
                        }
                    }
                    .textContentType(.password)
                    .submitLabel(.go)
                    .focused($focus, equals: .password)
                    .onSubmit(submit)
                } accessory: {
                    Button { showsPassword.toggle() } label: {
                        Image(systemName: showsPassword ? "eye" : "eye.slash")
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 44, minHeight: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showsPassword ? "隐藏密码" : "显示密码")
                }
                Toggle("在本机保存密码并自动续登", isOn: $automaticLogin)
                    .font(.subheadline)
                    .padding(.horizontal, 4)
            }
            .loginFormCard()
            Text(detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 6)
        }
    }
}

struct LearningSignInAlternative: View {
    let title: LocalizedStringKey
    var symbol: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                if let symbol { Image(systemName: symbol) }
                Text(title)
            }
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(.tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.tint)
    }
}

struct LearningSignInButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var title: LocalizedStringKey = "登录"
    var issue: String? = nil
    var ready = true
    var busy = false
    let action: () -> Void

    var body: some View {
        if let issue {
            Label(issue, systemImage: "exclamationmark.circle.fill")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .accessibilityAddTraits(.updatesFrequently)
        }
        Button(action: action) {
            HStack(spacing: 8) {
                if busy {
                    ProgressView().tint(.white)
                    Text("正在登录…")
                } else { Text(title) }
            }
        }
        .buttonStyle(LoginPrimaryButtonStyle(isLoading: busy, isActive: ready && !busy))
        .disabled(!ready || busy)
        .animation(reduceMotion ? nil : .snappy, value: busy)
    }
}
