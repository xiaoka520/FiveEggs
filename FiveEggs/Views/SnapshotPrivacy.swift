import SwiftUI

extension View {
    @ViewBuilder
    func maskCardBalanceInSwitcher() -> some View {
        #if os(iOS)
        privacySensitive()
            .mask { SnapshotMask(placeholder: false) }
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(.foreground.opacity(0.23))
                    .mask { SnapshotMask(placeholder: true) }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        #else
        privacySensitive()
        #endif
    }
}

#if os(iOS)
// The switcher can capture the window before a SwiftUI scenePhase update renders.
private struct SnapshotMask: UIViewRepresentable {
    let placeholder: Bool

    func makeUIView(context: Context) -> Mask {
        let view = Mask()
        view.placeholder = placeholder
        return view
    }

    func updateUIView(_ uiView: Mask, context: Context) {}

    final class Mask: UIView {
        var placeholder = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: UIScene.willDeactivateNotification, object: nil)
            center.removeObserver(self, name: UIScene.didActivateNotification, object: nil)
            guard let scene = window?.windowScene else { return }
            isUserInteractionEnabled = false
            backgroundColor = .black
            isHidden = (scene.activationState == .foregroundActive) == placeholder
            center.addObserver(self, selector: #selector(hideValue), name: UIScene.willDeactivateNotification, object: scene)
            center.addObserver(self, selector: #selector(reveal), name: UIScene.didActivateNotification, object: scene)
        }

        @objc private func hideValue() { isHidden = !placeholder }
        @objc private func reveal() { isHidden = placeholder }
    }
}
#endif
