#if os(macOS)
import AppKit

/// A view can disappear before the current OTP step ends. Keep only ownership
/// information in the timer, never the code or the user's next clipboard item.
@MainActor
final class OTPClipboard: NSObject {
    static let shared = OTPClipboard(pasteboard: .general)
    private let pasteboard: NSPasteboard
    private var changeCount: Int?
    private var expiry: Task<Void, Never>?

    init(pasteboard: NSPasteboard) {
        self.pasteboard = pasteboard
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(willTerminate(_:)),
                                               name: NSApplication.willTerminateNotification, object: nil)
    }

    func copy(_ code: String, expiresAt: Date?) -> Bool {
        guard !code.isEmpty, (expiresAt ?? .distantFuture) > .now else { return false }
        expiry?.cancel()
        changeCount = nil
        let count = pasteboard.prepareForNewContents(with: .currentHostOnly)
        guard pasteboard.setString(code, forType: .string), pasteboard.changeCount == count else { return false }
        guard let expiresAt else { return true }
        changeCount = count
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, expiresAt.timeIntervalSinceNow))) }
            catch { return }
            guard self?.changeCount == count else { return }
            self?.clearIfOwned()
        }
        return true
    }

    @objc private func willTerminate(_ notification: Notification) {
        clearIfOwned()
    }

    func clearIfOwned() {
        expiry?.cancel()
        expiry = nil
        defer { changeCount = nil }
        guard let changeCount, pasteboard.changeCount == changeCount else { return }
        pasteboard.clearContents()
    }
}
#else
import UIKit
import UniformTypeIdentifiers

@MainActor
struct OTPClipboard {
    static let shared = OTPClipboard()

    func copy(_ text: String, expiresAt: Date?) -> Bool {
        guard !text.isEmpty, (expiresAt ?? .distantFuture) > .now else { return false }
        var options: [UIPasteboard.OptionsKey: Any] = [.localOnly: true]
        if let expiresAt { options[.expirationDate] = expiresAt }
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]], options: options)
        return true
    }
}
#endif
