import SwiftUI

/// Assistive technology and large text users can confirm without a time limit.
struct TwoTapConfirmationButton: View {
    let title: LocalizedStringKey
    let confirmation: LocalizedStringKey
    var systemImage: String? = nil
    var role: ButtonRole? = nil
    var message: LocalizedStringKey? = nil
    let usesActionSheet: Bool
    let action: () -> Void
    @State private var armed = false
    @State private var showingConfirmation = false
    @State private var panelHeight: CGFloat = 180
    @Environment(\.accessibilityEnabled) private var accessibilityEnabled
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.destructiveForeground) private var destructiveForeground
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isEnabled) private var isEnabled

    private var usesDialog: Bool { accessibilityEnabled || typeSize.isAccessibilitySize }

    init(_ title: LocalizedStringKey, confirmation: LocalizedStringKey,
         systemImage: String? = nil, role: ButtonRole? = nil,
         message: LocalizedStringKey? = nil, usesActionSheet: Bool = false,
         action: @escaping () -> Void) {
        self.title = title
        self.confirmation = confirmation
        self.systemImage = systemImage
        self.role = role
        self.message = message
        self.usesActionSheet = usesActionSheet
        self.action = action
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if usesActionSheet {
                trigger
                    .tint(role == .destructive ? Color.red : Color.accentColor)
                    .sheet(isPresented: $showingConfirmation) {
                        ScrollView {
                            confirmationPanel
                                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: {
                                    if $0 > 0 { panelHeight = $0 }
                                }
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .presentationDetents([.height(panelHeight)])
                    }
            } else {
                trigger.alert(Text(title), isPresented: $showingConfirmation) {
                    Button(role: role, action: action) { Text(title) }
                        .disabled(!isEnabled)
                    Button("取消", role: .cancel) {}
                } message: {
                    if let message { Text(message) }
                }
            }
            if armed, let message {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .task(id: armed) {
            guard armed else { return }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            armed = false
        }
        .onChange(of: usesDialog) { reset() }
        .onDisappear { reset() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { reset() } }
        .onChange(of: isEnabled) { _, enabled in if !enabled { reset() } }
    }

    private var confirmationPanel: some View {
        VStack(spacing: 12) {
            if let message { Text(message) }
            Button(role: role) {
                guard isEnabled, showingConfirmation else { return }
                showingConfirmation = false
                action()
            } label: {
                Text(title).frame(maxWidth: .infinity)
            }
            .disabled(!isEnabled)
            .foregroundStyle(role == .destructive ? destructiveForeground : Color.accentColor)
            .tint(role == .destructive ? Color.red : Color.accentColor)
            Button(role: .cancel) { showingConfirmation = false } label: {
                Text("取消").frame(maxWidth: .infinity)
            }
            .tint(.primary)
            .keyboardShortcut(.cancelAction)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .padding(20)
    }

    private var trigger: some View {
        Button(role: role) {
            if usesDialog {
                showingConfirmation = true
            } else if armed {
                armed = false
                action()
            } else {
                armed = true
            }
        } label: {
            if let systemImage {
                Label(armed ? confirmation : title, systemImage: systemImage)
            } else {
                Text(armed ? confirmation : title)
            }
        }
        .foregroundStyle(role == .destructive ? destructiveForeground : Color.accentColor)
        .accessibilityHint(usesDialog ? Text("请在确认框中确认或取消") :
            (armed ? Text("再次点击执行，五秒后自动取消") : Text("点击后需要再次确认")))
    }

    private func reset() {
        armed = false
        showingConfirmation = false
    }
}

#Preview {
    Form {
        TwoTapConfirmationButton("移除学校登录密钥", confirmation: "再次点击确认移除", role: .destructive,
                                 message: "撤销学校设备登记后清理本机密钥。") {}
    }
}
