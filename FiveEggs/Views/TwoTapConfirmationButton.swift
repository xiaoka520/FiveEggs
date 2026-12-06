import SwiftUI

/// Keeps confirmation at the action's original location; expires after five seconds.
struct TwoTapConfirmationButton: View {
    let title: LocalizedStringKey
    let confirmation: LocalizedStringKey
    var systemImage: String? = nil
    var role: ButtonRole? = nil
    var message: LocalizedStringKey? = nil
    let action: () -> Void
    @State private var armed = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: LocalizedStringKey, confirmation: LocalizedStringKey,
         systemImage: String? = nil, role: ButtonRole? = nil,
         message: LocalizedStringKey? = nil, action: @escaping () -> Void) {
        self.title = title
        self.confirmation = confirmation
        self.systemImage = systemImage
        self.role = role
        self.message = message
        self.action = action
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(role: role) {
                if armed {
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
            .foregroundStyle(role == .destructive ? Color.red : Color.accentColor)
            .accessibilityHint(armed ? Text("再次点击执行，五秒后自动取消") : Text("点击后需要再次确认"))
            if armed, let message {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .task(id: armed) {
            guard armed else { return }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            armed = false
        }
        .onDisappear { armed = false }
        .onChange(of: scenePhase) { _, phase in if phase != .active { armed = false } }
        .onChange(of: isEnabled) { _, enabled in if !enabled { armed = false } }
    }
}

#Preview {
    Form {
        TwoTapConfirmationButton("移除学校登录密钥", confirmation: "再次点击确认移除", role: .destructive,
                                 message: "撤销学校设备登记后清理本机密钥。") {}
    }
}
