import Foundation
import Testing
import WebKit
@testable import FiveEggs

@MainActor
struct WebKitLifecycleTests {
    @Test func browserIsCreatedLazilyOnceAndLoadsEachURLOnce() {
        var owner = WebKitBrowserOwner()
        let url = URL(string: "https://bkjx.wust.edu.cn/jsxsd/")!
        #expect(owner.preparation == .unprepared && owner.webView == nil)
        owner.load(url)
        #expect(owner.webView == nil)

        var creations = 0
        owner.prepare {
            creations += 1
            return WebKitLifecycle.makeNonPersistentWebView()
        }
        owner.prepare { creations += 1; return WebKitLifecycle.makeNonPersistentWebView() }
        #expect(owner.preparation == .ready && creations == 1)
        #expect(owner.webView?.configuration.websiteDataStore.isPersistent == false)

        let state = WebKitLoadState()
        #expect(state.beginLoad(url))
        #expect(!state.beginLoad(url))
        let other = URL(string: "https://auth.wust.edu.cn/authserver/login")!
        #expect(state.beginLoad(other))
        #expect(!state.beginLoad(other))
    }
}
