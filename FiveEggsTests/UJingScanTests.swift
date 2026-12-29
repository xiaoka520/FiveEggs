#if os(iOS)
import CoreImage
import Testing
import UIKit
import WUSTFoundation
@testable import FiveEggs

@MainActor
struct UJingScanTests {
    @Test func scanImageTwiceAndRestore() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = LaundrySession(studentID: suite, defaults: defaults)
        let prefs = session.ujingPreferences
        try session.setUJingCredential(UJingCredential(token: "fixture"))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WasherFixture.self]
        let service = UJingDiscovery(session: URLSession(configuration: config))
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
        let code = try await UJingCheckoutView.readCode(data)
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
