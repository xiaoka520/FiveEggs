import Foundation
import WebKit
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

#if canImport(SwiftUI)
import SwiftUI

#if canImport(UIKit)
/// The iOS/macOS representable surface. Returning a plain UIView while the owner is nil
/// avoids constructing WebKit during sheet preparation.
@MainActor
protocol FiveEggsPlatformBrowser: UIViewRepresentable where UIViewType == UIView {}
#elseif canImport(AppKit)
@MainActor
protocol FiveEggsPlatformBrowser: NSViewRepresentable where NSViewType == NSView {}
#endif
#endif

/// Testable lifecycle state. No method in this enum constructs a WKWebView or WebKit store.
enum BrowserPreparation: Equatable {
    case unprepared
    case ready
}

@MainActor
struct WebKitBrowserOwner {
    private(set) var preparation: BrowserPreparation = .unprepared
    private(set) var webView: WKWebView?
    private(set) var loadState = WebKitLoadState()

    mutating func prepare(makeWebView: () -> WKWebView) {
        guard webView == nil else { return }
        webView = makeWebView()
        preparation = .ready
    }

    mutating func load(_ url: URL) {
        guard let webView else { return }
        WebKitLifecycle.load(url, in: webView, state: loadState)
    }
}

/// State shared by the preparation tasks and the representable's make step.
@MainActor
final class WebKitLoadState {
    private var loadedURL: URL?

    /// Returns true only for the first request for this URL. The state is set before the
    /// caller performs the load, so a re-entrant/remounted representable cannot load twice.
    func beginLoad(_ url: URL) -> Bool {
        guard loadedURL != url else { return false }
        loadedURL = url
        return true
    }
}

@MainActor
enum WebKitLifecycle {
    /// Called only from a presented sheet's main-actor task, never from a property initialiser.
    static func makeNonPersistentWebView(
        dataStore: WKWebsiteDataStore? = nil
    ) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore ?? .nonPersistent()
        return WKWebView(frame: .zero, configuration: configuration)
    }

    static func load(_ url: URL, in webView: WKWebView, state: WebKitLoadState) {
        guard state.beginLoad(url) else { return }
        webView.load(URLRequest(url: url))
    }

    #if canImport(UIKit)
    /// A plain UIView avoids touching WebKit while the owner is still preparing the browser.
    static func makePlaceholderView() -> UIView { UIView() }
    #elseif canImport(AppKit)
    static func makePlaceholderView() -> NSView { NSView() }
    #endif
}
