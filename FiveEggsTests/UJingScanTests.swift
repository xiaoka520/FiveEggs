#if os(iOS)
import CoreImage
import Testing
import UIKit
import WUSTFoundation
@testable import FiveEggs

@MainActor
struct UJingScanTests {
    @Test func washerSwitchRequiresDeviceMatch() {
        for name in ["吹风机", "电吹风", "风筒", "烘干机", "直饮水机", "热水淋浴", "0901"] {
            let device = LaundryScanDevice.reviewWasher(name, room: "洗衣房")
            #expect(!device.isWasher)
        }
        #expect(LaundryScanDevice.reviewWasher("电吹风", room: "洗衣房").symbolName == "wind")
        #expect(LaundryScanDevice.example.isWasher)
    }

    @Test func life798Routes() throws {
        let link = "https://i.hnkzy.com/q/1/001234567890123"
        let other = "https://i.ilife798.com/q/1/001234567890123"
        let device = try #require(UtilityDevice(link))
        #expect(try LaundryDeviceCode.select([link, other]) == .life798(device))
        #expect(throws: LaundryDeviceStartError.ambiguousQRCodes) {
            try LaundryDeviceCode.select([link, "https://h5.qiekj.com/skip?NQT=fixture"])
        }
        for bad in [link + "?id=2", link + "/2", link + "%26", "https://i.hnkzy.com.evil.org/q/1/12345678",
                    "https://i.hnkzy.com/q/2/12345678", "001234567890123"] {
            #expect(UtilityDevice(bad) == nil)
        }
        let url = try #require(UtilityDevice.destination(for: device))
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.first { $0.name == "query" }?.value == "qrCode=" + other)
        #expect(items.first { $0.name == "page" }?.value == "pages/index/index?isShowAd=false")
    }

    @Test func routeLaundryCodes() throws {
        let link = "https://q.ujing.com.cn/ucqrc/index.html?cd=12345"
        let pangguai = "https://h5.qiekj.com/skip?NQT=fixture"
        #expect(try LaundryDeviceCode.select(["https://example.org", link, link]) == .ujing(link))
        let code = try LaundryQRCode(scannedText: pangguai)
        #expect(try LaundryDeviceCode.select([pangguai]) == .pangguai(code))
        #expect(throws: LaundryDeviceStartError.ambiguousQRCodes) {
            try LaundryDeviceCode.select([link, pangguai])
        }
        #expect(throws: LaundryDeviceStartError.qrCodeNotFound) {
            try LaundryDeviceCode.select(["https://example.org"])
        }
    }

    @Test func scanImageTwiceAndRestore() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = LaundrySession(studentID: suite, defaults: defaults)
        let prefs = session.ujingPreferences
        try session.setUJingCredential(SmartLaundryCredential(token: "fixture"))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WasherFixture.self]
        let service = SmartLaundryDiscovery(session: URLSession(configuration: config))
        let checkout = UJingCheckoutView(session: session, service: service, version: session.ujingModifiedAt)
        let payload = "https://app.littleswan.com/u_download.html?type=Ujing&uuid=fixture"
        let qr = try #require(CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data(payload.utf8)])?.outputImage)
        // Include the quiet zone around the symbol, as a printed label would.
        let scaled = qr.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        let frame = scaled.extent.insetBy(dx: -48, dy: -48)
        let label = scaled.composited(over: CIImage(color: .white).cropped(to: frame))
        let renderer = CIContext(options: [.useSoftwareRenderer: true])
        let image = try #require(renderer.createCGImage(label, from: frame))
        let data = try #require(UIImage(cgImage: image).pngData())
        guard case .ujing(let code) = try await LaundryDeviceCode.read(data) else {
            Issue.record("Expected UJing")
            return
        }
        #expect(code == payload)
        _ = try await checkout.scanAndRecord(code, preferences: prefs)
        var saved = try #require(prefs.savedWashers.first)
        #expect(saved.deviceNo == "02")
        saved.note = "靠窗"
        prefs.saveWasher(saved)
        _ = try await checkout.scanAndRecord(code, preferences: prefs)
        let restored = LaundryPreferences(storage: session.storage, provider: .ujing)
        #expect(restored.savedWashers == [saved])
        #expect(try #require(restored.snapshot).range(of: Data(payload.utf8)) == nil)
    }
}

private final class WasherFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url else { return }
        let data: String
        switch url.path {
        case "/api/v1/devices/scanWasherCode":
            data = #"{"result":{"deviceId":"A","createOrderEnabled":true}}"#
        case "/api/v1/app/washer/devices/program/info":
            data = #"{"deviceId":"A","deviceTypeId":1,"storeId":"B","storeName":"示例","deviceNo":"02","deviceWashModel":[]}"#
        default: client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{\"code\":0,\"data\":\(data)}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
#endif
