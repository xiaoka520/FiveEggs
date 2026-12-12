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
    func testPasswordRecoveryOpensFromLoginFooter() {
        let app = XCUIApplication()
        app.launchArguments += ["-restoreCampusSession", "NO", "-cloudSyncEnabled", "NO", "-AppleLanguages", "(zh-Hans)"]
        app.launch()

        let forgotPassword = app.buttons["忘记密码"]
        let networkSettings = app.buttons["网络设置"]
        XCTAssertTrue(forgotPassword.waitForExistence(timeout: 10))
        XCTAssertTrue(networkSettings.exists)
        XCTAssertLessThan(forgotPassword.frame.maxX, networkSettings.frame.minX)
        XCTAssertEqual(forgotPassword.frame.midY, networkSettings.frame.midY, accuracy: 1)
        XCTAssertLessThan(app.frame.maxY - forgotPassword.frame.maxY, 80)
        let footerY = forgotPassword.frame.midY
        let footerScreenshot = XCTAttachment(screenshot: app.screenshot())
        footerScreenshot.name = "登录页底部"
        footerScreenshot.lifetime = .keepAlways
        add(footerScreenshot)

        let account = app.textFields["login.studentID"]
        account.tap()
        account.typeText("2026000000")
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        XCTAssertEqual(forgotPassword.frame.midY, footerY, accuracy: 1)
        app.swipeDown()
        forgotPassword.tap()

        XCTAssertTrue(app.navigationBars["忘记密码"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["学号 / 工号"].value as? String, "2026000000")
        let captcha = app.buttons["passwordRecovery.captcha"]
        let captchaLoaded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "更换验证码"), object: captcha)
        XCTAssertEqual(XCTWaiter.wait(for: [captchaLoaded], timeout: 10), .completed)
        let next = app.buttons["下一步"]
        XCTAssertGreaterThan(next.frame.minY - captcha.frame.maxY, 16)
        XCTAssertFalse(next.isEnabled)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "忘记密码"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        XCTAssertFalse(app.buttons["已有邮件验证链接"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["打开学校找回密码页面"].firstMatch.exists)
        let answer = app.textFields["图形验证码"]
        answer.tap()
        answer.typeText("ABCD")
        XCTAssertTrue(next.isEnabled)
        captcha.tap()
        XCTAssertFalse(app.progressIndicators.firstMatch.exists)
        XCTAssertEqual(answer.value as? String, "图形验证码")
        XCTAssertFalse(next.isEnabled)
        app.buttons["关闭"].tap()
        XCTAssertTrue(networkSettings.waitForExistence(timeout: 5))
    }

    @MainActor
    func testReviewPasswordRecoveryUsesSimulatedSMS() {
        let app = XCUIApplication()
        app.launchArguments += ["-restoreCampusSession", "NO", "-cloudSyncEnabled", "NO", "-AppleLanguages", "(zh-Hans)"]
        app.launch()

        let account = app.textFields["login.studentID"]
        XCTAssertTrue(account.waitForExistence(timeout: 10))
        account.tap()
        account.typeText("fiveeggs-review")
        app.swipeDown()
        app.buttons["忘记密码"].tap()
        XCTAssertTrue(app.staticTexts["演示模式"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["打开学校找回密码页面"].firstMatch.exists)
        let answer = app.textFields["图形验证码"]
        answer.tap()
        answer.typeText("4826")
        app.buttons["下一步"].tap()
        XCTAssertTrue(app.buttons["发送短信验证码"].waitForExistence(timeout: 5))
        answer.tap()
        answer.typeText("4826")
        app.buttons["发送短信验证码"].tap()
        let code = app.textFields["短信验证码"]
        XCTAssertTrue(code.isEnabled)
        code.tap()
        code.typeText("123456")
        app.buttons["验证"].tap()

        let password = app.secureTextFields["新密码"]
        XCTAssertTrue(password.waitForExistence(timeout: 5))
        password.tap()
        password.typeText("ExamplePassword26!")
        let confirmation = app.secureTextFields["再次输入新密码"]
        confirmation.tap()
        confirmation.typeText("ExamplePassword26!")
        app.buttons["重置密码"].tap()
        XCTAssertTrue(app.staticTexts["演示密码重置完成"].waitForExistence(timeout: 5))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "演示密码重置完成"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        app.buttons["返回登录"].tap()
        XCTAssertEqual(account.value as? String, "fiveeggs-review")
        enterReviewPassword(in: app)
    }

    @MainActor
    func testReviewCloudControlsAndLaundryShortcut() {
        let app = XCUIApplication()
        app.launchArguments += ["-restoreCampusSession", "NO", "-cloudSyncEnabled", "NO", "-AppleLanguages", "(zh-Hans)"]
        app.launch()
        let account = app.textFields["login.studentID"]
        XCTAssertTrue(account.waitForExistence(timeout: 10))
        account.tap()
        account.typeText("fiveeggs-review")
        enterReviewPassword(in: app)

        app.buttons["我"].tap()
        app.buttons["设置"].tap()
        let cloudSettings = app.buttons["iCloud 同步"]
        for _ in 0..<3 where !cloudSettings.isHittable { app.swipeUp() }
        XCTAssertTrue(cloudSettings.isHittable)
        cloudSettings.tap()
        let passkey = app.switches["通行密钥"]
        let otp = app.switches["安全令牌（OTP）"]
        XCTAssertTrue(passkey.waitForExistence(timeout: 5))
        XCTAssertTrue(otp.exists)
        passkey.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertEqual(passkey.value as? String, "0")
        XCTAssertEqual(otp.value as? String, "1")
        app.switches["打开 iCloud 同步"].coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertTrue(app.switches["学校课表与教学日历"].exists)
        XCTAssertTrue(app.switches["自定义课程"].exists)
        if !passkey.exists { app.swipeUp() }
        XCTAssertEqual(passkey.value as? String, "0")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "演示 iCloud 同步与钥匙串"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        XCUIDevice.shared.press(.home)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let icon = springboard.icons.matching(NSPredicate(format: "label IN %@", ["五颗蛋", "FiveEggs"])).firstMatch
        for _ in 0..<3 where !icon.exists { springboard.swipeLeft() }
        XCTAssertTrue(icon.waitForExistence(timeout: 5))
        icon.press(forDuration: 1)
        springboard.buttons.matching(NSPredicate(format: "label IN %@", ["扫码用机", "Scan a Machine"])).firstMatch.tap()
        XCTAssertTrue(app.buttons["洗衣机 08"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["直饮水机 03"].exists)
        XCTAssertTrue(app.buttons["热水淋浴 06"].exists)
    }

    @MainActor
    private func enterReviewPassword(in app: XCUIApplication) {
        let password = app.secureTextFields["login.password"]
        password.tap()
        password.typeText("FiveEggsReview2026")
        let agreement = app.buttons["同意用户服务协议及隐私政策"]
        if agreement.exists && agreement.value as? String != "已勾选" { agreement.tap() }
        app.buttons["login.submit"].tap()
        XCTAssertTrue(app.staticTexts["演示模式"].waitForExistence(timeout: 10))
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
