#if !os(watchOS)
import AppIntents

// Foreground actions run in the app. The widget only needs their metadata.
struct CampusCodeIntent: AppIntent {
    static let title: LocalizedStringResource = "打开校园码"
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor func perform() async throws -> some IntentResult {
        #if !CAMPUS_WIDGET_EXTENSION
        AppDebug.log("shortcut.run \(Self.self)")
        FiveEggsRuntime.shared.shortcutDestination = .identityCode
        #endif
        return .result()
    }
}
#endif
