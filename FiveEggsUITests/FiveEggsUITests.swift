//
//  FiveEggsUITests.swift
//  FiveEggsUITests
//
//  Created by 曹恩铭 on 2026/11/27.
//

import XCTest

final class FiveEggsUITests: XCTestCase {

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.

        // In UI tests it is usually best to stop immediately when a failure occurs.
        continueAfterFailure = false

        // In UI tests it’s important to set the initial state - such as interface orientation - required for your tests before they run. The setUp method is a good place to do this.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    @MainActor
    func testExample() throws {
        // UI tests must launch the application that they test.
        let app = XCUIApplication()
        app.launch()

        // Use XCTAssert and related functions to verify your tests produce the correct results.
        // XCUIAutomation Documentation
        // https://developer.apple.com/documentation/xcuiautomation
    }

    @MainActor
    func testCloudSyncSettingsAreAvailableBeforeCampusLogin() throws {
        let app = XCUIApplication()
        app.launchArguments += [
            "-restoreCampusSession", "NO",
            "-cloudSyncEnabled", "NO",
            "-AppleLanguages", "(zh-Hans)"
        ]
        app.launch()

        let entry = app.buttons["iCloud 同步"]
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        if !entry.isHittable { app.swipeUp() }
        entry.tap()
        let toggle = app.switches["同步账号与课表"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertFalse(app.buttons["立即同步"].exists)

        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "iCloud 同步设置"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor
    func testReviewSecurityAndSettingsFlow() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-restoreCampusSession", "NO", "-cloudSyncEnabled", "NO", "-AppleLanguages", "(zh-Hans)"]
        app.launch()
        let account = app.textFields["login.studentID"]
        XCTAssertTrue(account.waitForExistence(timeout: 15))
        account.tap()
        account.typeText("fiveeggs-review")
        let password = app.secureTextFields["login.password"]
        password.tap()
        password.typeText("FiveEggsReview2026")
        let agreement = app.buttons["同意用户服务协议及隐私政策"]
        if agreement.exists && agreement.value as? String != "已勾选" { agreement.tap() }
        app.buttons["login.submit"].tap()
        XCTAssertTrue(app.staticTexts["演示模式"].waitForExistence(timeout: 10))
        app.buttons["我"].tap()
        app.buttons["设置"].tap()
        XCTAssertTrue(app.buttons["学校通行密钥"].waitForExistence(timeout: 5))
        app.buttons["学校通行密钥"].tap()
        app.buttons["登记静默登录密钥"].tap()
        XCTAssertTrue(app.buttons["获取验证码"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["未发送"].exists)
        app.buttons["获取验证码"].tap()
        let code = app.textFields["验证码"]
        code.tap()
        code.typeText("000000")
        app.buttons["验证并继续"].tap()
        XCTAssertTrue(app.staticTexts["演示验证码为 123456，请检查后重试。"].waitForExistence(timeout: 5))
        // Input is cleared after submission, as in the production verification form.
        code.tap()
        code.typeText("123456")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "演示二次验证"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["验证并继续"].tap()
        XCTAssertTrue(app.buttons["重新登记静默密钥"].waitForExistence(timeout: 5))
        let settingsScreenshot = XCTAttachment(screenshot: app.screenshot())
        settingsScreenshot.name = "演示通行密钥设置"
        settingsScreenshot.lifetime = .keepAlways
        add(settingsScreenshot)
        XCTAssertTrue(app.switches[LoginBiometricLabel(app)].exists)
        app.buttons["移除学校登录密钥"].tap()
        app.buttons["再次点击确认移除"].tap()
        XCTAssertTrue(app.buttons["获取验证码"].waitForExistence(timeout: 5))
        app.buttons["获取验证码"].tap()
        app.textFields["验证码"].tap()
        app.textFields["验证码"].typeText("123456")
        app.buttons["验证并继续"].tap()
        XCTAssertTrue(app.buttons["登记静默登录密钥"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func LoginBiometricLabel(_ app: XCUIApplication) -> String {
        for title in ["使用 Face ID 登录", "使用 Touch ID 登录", "使用通行密钥登录"] where app.switches[title].exists { return title }
        return "使用 Face ID 登录"
    }

    @MainActor
    func testCaptureAppStoreScreenshots() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-restoreCampusSession", "NO", "-cloudSyncEnabled", "NO", "-AppleLanguages", "(zh-Hans)"]
        app.launch()
        let account = app.textFields["login.studentID"]
        XCTAssertTrue(account.waitForExistence(timeout: 15))
        account.tap()
        account.typeText("fiveeggs-review")
        let password = app.secureTextFields["login.password"]
        password.tap()
        password.typeText("FiveEggsReview2026")
        let agreement = app.buttons["同意用户服务协议及隐私政策"]
        if agreement.exists && agreement.value as? String != "已勾选" { agreement.tap() }
        app.buttons["login.submit"].tap()
        XCTAssertTrue(app.staticTexts["演示模式"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["课表"].waitForExistence(timeout: 5))
        captureStoreScreenshot(app, name: "01-课表")
        app.buttons["工具"].tap()
        XCTAssertTrue(app.buttons["课程成绩"].waitForExistence(timeout: 5))
        captureStoreScreenshot(app, name: "02-校园工具")
        app.buttons["课程成绩"].tap()
        XCTAssertTrue(app.navigationBars["课程成绩"].waitForExistence(timeout: 5))
        captureStoreScreenshot(app, name: "03-课程成绩")
        app.buttons["我"].tap()
        app.buttons["设置"].tap()
        XCTAssertTrue(app.buttons["学校通行密钥"].waitForExistence(timeout: 5))
        captureStoreScreenshot(app, name: "04-设置")
    }

    @MainActor
    private func captureStoreScreenshot(_ app: XCUIApplication, name: String) {
        Thread.sleep(forTimeInterval: 2)
        let device = app.windows.firstMatch.frame.width > 600 ? "iPad13" : "iPhone"
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = device + "-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testLaunchPerformance() throws {
        // This measures how long it takes to launch your application.
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            XCUIApplication().launch()
        }
    }
}
