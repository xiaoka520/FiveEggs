import SwiftUI

enum PasskeyRegistrationStage: Int, CaseIterable {
    case account, device, confirmation, completed

    var title: LocalizedStringKey {
        switch self {
        case .account: "验证校园账号"
        case .device: "登记本机设备密钥"
        case .confirmation: "验证并保存"
        case .completed: "登记完成"
        }
    }
}

struct PasskeyRegistrationProgress: View {
    let stage: PasskeyRegistrationStage
    let isBusy: Bool
    var removing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(PasskeyRegistrationStage.allCases.filter { $0 != .completed }, id: \.self) { step in
                HStack(spacing: 14) {
                    indicator(for: step)
                        .frame(width: 24, height: 24)
                        .accessibilityHidden(true)
                    Text(title(for: step))
                        .fontWeight(stage == step ? .semibold : .regular)
                        .foregroundStyle(step.rawValue <= stage.rawValue ? .primary : .secondary)
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                .accessibilityValue(step.rawValue < stage.rawValue ? Text("已完成") :
                    (stage == step ? Text(isBusy ? "进行中" : "等待继续") : Text("未开始")))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func title(for step: PasskeyRegistrationStage) -> LocalizedStringKey {
        guard removing else { return step.title }
        switch step {
        case .account: return "验证校园账号"
        case .device: return "撤销学校设备密钥"
        case .confirmation: return "清理本机登录关联"
        case .completed: return "移除完成"
        }
    }

    @ViewBuilder
    private func indicator(for step: PasskeyRegistrationStage) -> some View {
        if step.rawValue < stage.rawValue {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint)
        } else if stage == step, isBusy {
            ProgressView().controlSize(.small)
        } else {
            Image(systemName: "circle").foregroundStyle(.secondary)
        }
    }
}

#Preview {
    PasskeyRegistrationProgress(stage: .device, isBusy: true).padding(24)
}
