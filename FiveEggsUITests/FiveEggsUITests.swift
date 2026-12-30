//
//  FiveEggsUITests.swift
//  FiveEggsUITests
//
//  Created by 曹恩铭 on 2026/11/27.
//

import XCTest

final class FiveEggsUITests: XCTestCase {

    private let reviewAccount = "0000000000"

    @MainActor
    private func openPrivacySettings(_ app: XCUIApplication) {
        let entry = app.buttons["profile.privacy"]
        for _ in 0..<4 where !entry.isHittable { app.swipeUp() }
        XCTAssertTrue(entry.isHittable)
        entry.tap()
        XCTAssertTrue(app.buttons["privacy.cloud"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testPrivacyDataNavigation() throws {
        let app = XCUIApplication()
        app.launch()
        guard app.buttons["我"].waitForExistence(timeout: 10) else {
            throw XCTSkip("需要已登录的中文界面")
        }
        app.buttons["我"].tap()
        XCTAssertTrue(app.buttons["设置"].waitForExistence(timeout: 5))
        let entry = app.buttons["profile.privacy"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(entry.frame.minY, app.buttons["设置"].frame.minY)
        let row = XCTAttachment(screenshot: entry.screenshot())
        row.name = "PrivacyEntry"
        row.lifetime = .keepAlways
        add(row)
        openPrivacySettings(app)
        let preview = XCTAttachment(screenshot: app.screenshot())
        preview.name = "PrivacyData"
        preview.lifetime = .keepAlways
        add(preview)
        for (id, title) in [("privacy.learnMore", "隐私政策"), ("privacy.cache", "缓存设置"), ("privacy.cloud", "iCloud 同步"),
                            ("privacy.keychain", "iCloud 钥匙串"), ("privacy.meter", "宿舍用电记录与提醒"),
                            ("退出后保留什么", "退出后保留什么")] {
            let entry = app.buttons[id]
            if !entry.isHittable { app.swipeUp() }
            entry.tap()
            let bar = app.navigationBars[title]
            XCTAssertTrue(bar.waitForExistence(timeout: 5))
            if id == "privacy.meter" {
                XCTAssertTrue(app.switches["cloud.meterHistory"].exists)
            }
            if id == "privacy.cloud" {
                let shot = XCTAttachment(screenshot: app.screenshot())
                shot.name = "CloudSettings"
                shot.lifetime = .keepAlways
                add(shot)
            }
            bar.buttons.firstMatch.tap()
            XCTAssertTrue(app.buttons["privacy.cloud"].waitForExistence(timeout: 5))
        }
    }

    @MainActor
    private func enterReviewAccount(_ account: XCUIElement) -> Bool {
        if let text = account.value as? String, text != account.placeholderValue, !text.isEmpty {
            account.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5)).tap()
            account.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: text.count))
        }
        account.typeText(reviewAccount)
        guard account.value as? String == reviewAccount else {
            XCTFail("Demo account was not entered exactly. Skipping login.")
            return false
        }
        return true
    }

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
    func testLoginErrorExposesAccessibleMessage() {
        let app = XCUIApplication()
        app.launchArguments += ["-restoreCampusSession", "NO", "-cloudSyncEnabled", "NO", "-AppleLanguages", "(zh-Hans)"]
        app.launch()
        let account = app.textFields["login.studentID"]
        XCTAssertTrue(account.waitForExistence(timeout: 10))
        account.tap()
        guard enterReviewAccount(account) else { return }
        let password = app.secureTextFields["login.password"]
        password.tap()
        password.typeText("incorrect-demo-password")
        let agreement = app.buttons["同意用户服务协议及隐私政策"]
        if agreement.exists && agreement.value as? String != "已勾选" { agreement.tap() }
        let submit = app.buttons["login.submit"]
        guard submit.wait(for: \.isEnabled, toEqual: true, timeout: 3) else {
            XCTFail("The login button did not enable after entering the demo credentials.")
            return
        }
        submit.tap()
        let error = app.descendants(matching: .any)["login.error"]
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        XCTAssertEqual(error.label, "演示账户密码有误。")
    }

    @MainActor
    func testLoginDiagnosticsExport() {
        let app = XCUIApplication()
        app.launchArguments += ["-restoreCampusSession", "NO", "-cloudSyncEnabled", "NO", "-AppleLanguages", "(zh-Hans)"]
        app.launch()
        let logs = app.buttons["诊断日志"]
        XCTAssertTrue(logs.waitForExistence(timeout: 10))
        logs.tap()
        let export = app.buttons["导出日志"]
        XCTAssertTrue(export.waitForExistence(timeout: 5))
        XCTAssertTrue(export.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        export.tap()
        let save = app.buttons.matching(NSPredicate(format: "label IN %@", ["保存", "存储", "Save"])).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 5))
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
        guard enterReviewAccount(account) else { return }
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
        XCTAssertEqual(account.value as? String, reviewAccount)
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
        guard enterReviewAccount(account) else { return }
        enterReviewPassword(in: app)
        XCTAssertFalse(app.staticTexts["演示模式"].exists)
        XCTAssertFalse(app.buttons["退出演示"].exists)
        app.buttons["我"].tap()
        let badge = app.buttons["演示账号"]
        XCTAssertTrue(badge.waitForExistence(timeout: 5))
        badge.tap()
        XCTAssertTrue(app.navigationBars["演示说明"].waitForExistence(timeout: 5))
        app.buttons["关闭"].tap()
        openPrivacySettings(app)
        app.buttons["privacy.keychain"].tap()
        let passkey = app.switches["通行密钥"]
        let otp = app.switches["安全令牌（OTP）"]
        XCTAssertTrue(passkey.waitForExistence(timeout: 5))
        XCTAssertTrue(otp.exists)
        passkey.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertEqual(passkey.value as? String, "0")
        XCTAssertEqual(otp.value as? String, "1")
        app.navigationBars["iCloud 钥匙串"].buttons.firstMatch.tap()
        app.buttons["privacy.cloud"].tap()
        app.switches["打开 iCloud 同步"].coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertTrue(app.switches["学校课表与教学日历"].exists)
        XCTAssertTrue(app.switches["自定义课程"].exists)
        let history = app.switches["cloud.meterHistory"]
        if !history.isHittable { app.swipeUp() }
        XCTAssertEqual(history.value as? String, "0")
        history.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        app.navigationBars["iCloud 同步"].buttons.firstMatch.tap()
        app.buttons["privacy.meter"].tap()
        XCTAssertEqual(history.value as? String, "1")
        app.navigationBars["宿舍用电记录与提醒"].buttons.firstMatch.tap()
        app.buttons["privacy.keychain"].tap()
        XCTAssertTrue(passkey.waitForExistence(timeout: 5))
        XCTAssertEqual(passkey.value as? String, "0")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "演示 iCloud 同步与钥匙串"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        #if os(iOS)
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
        #endif
    }

    @MainActor
    private func enterReviewPassword(in app: XCUIApplication, submitWithKeyboard: Bool = false) {
        let password = app.secureTextFields["login.password"]
        password.tap()
        password.typeText("FiveEggsReview2026")
        let agreement = app.buttons["同意用户服务协议及隐私政策"]
        if agreement.exists && agreement.value as? String != "已勾选" { agreement.tap() }
        if submitWithKeyboard {
            password.typeText("\n")
        } else {
            app.buttons["login.submit"].tap()
        }
        XCTAssertTrue(app.buttons["我"].waitForExistence(timeout: 10))
    }

    #if os(iOS)
    @MainActor
    func testLargeTextSignOutCancellation() {
        let app = XCUIApplication()
        app.launchArguments = ["-restoreCampusSession", "NO", "-cloudSyncEnabled", "NO",
                               "-AppleLanguages", "(zh-Hans)", "-UIPreferredContentSizeCategoryName",
                               "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let account = app.textFields["login.studentID"]
        XCTAssertTrue(account.waitForExistence(timeout: 10))
        account.tap()
        guard enterReviewAccount(account) else { return }
        enterReviewPassword(in: app, submitWithKeyboard: true)
        app.tabBars.buttons["我"].tap()
        let signOut = app.buttons["退出登录"]
        XCTAssertTrue(signOut.waitForExistence(timeout: 5))
        signOut.tap()
        let cancel = app.buttons["取消"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.8)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        XCTAssertTrue(signOut.isHittable)
    }

    @MainActor
    private func openDemoTimetable() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-restoreCampusSession", "NO", "-cloudSyncEnabled", "NO", "-AppleLanguages", "(zh-Hans)"]
        app.launch()
        let account = app.textFields["login.studentID"]
        XCTAssertTrue(account.waitForExistence(timeout: 15))
        account.tap()
        guard enterReviewAccount(account) else { return app }
        enterReviewPassword(in: app, submitWithKeyboard: true)
        XCTAssertTrue(app.buttons["下一周"].waitForExistence(timeout: 8))
        return app
    }

    @MainActor
    func testCampusGroupOrder() {
        let app = openDemoTimetable()
        app.buttons["工具"].tap()
        let life = app.staticTexts["校园生活"]
        let services = app.staticTexts["校园服务"]
        let library = app.buttons["tools.library"]
        let shuttle = app.buttons["tools.shuttle"]
        XCTAssertTrue(life.waitForExistence(timeout: 5))
        if !shuttle.isHittable { app.swipeUp() }
        XCTAssertTrue(shuttle.waitForExistence(timeout: 4))
        XCTAssertTrue(library.exists && services.exists)
        XCTAssertTrue(life.frame.minY < services.frame.minY || life.frame.minX < services.frame.minX)
        XCTAssertTrue(library.frame.minY < shuttle.frame.minY || library.frame.minX < shuttle.frame.minX)
        captureStoreScreenshot(app, name: "campus-group-order")
    }

    @MainActor
    func testSectionRulerSelection() {
        let app = openDemoTimetable()
        let slot = app.descendants(matching: .any)["周六，第 7 至 8 节"].firstMatch
        XCTAssertTrue(slot.waitForExistence(timeout: 5))
        slot.press(forDuration: 0.8)
        let ruler = app.descendants(matching: .any)["节次"].firstMatch
        XCTAssertTrue(ruler.waitForExistence(timeout: 5))
        let frame = ruler.frame
        func select(_ section: Int, _ text: String) {
            ruler.coordinate(withNormalizedOffset: CGVector(dx: (CGFloat(section) - 0.5) / 12, dy: 0.3)).tap()
            XCTAssertTrue((ruler.value as? String)?.contains(text) == true)
            XCTAssertEqual(ruler.frame, frame)
        }
        select(5, "5–6")
        select(7, "7–8")
        select(5, "5–6")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "section-ruler"
        shot.lifetime = .keepAlways
        add(shot)
        select(5, "第 5 节")
    }

    @MainActor
    func testOtherWeekTimetable() {
        let app = openDemoTimetable()
        let course = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "形势与政策")).firstMatch
        XCTAssertFalse(course.exists)
        app.buttons["我"].tap()
        app.buttons["设置"].tap()
        let toggle = app.switches["timetable.showOtherWeeks"].firstMatch
        for _ in 0..<4 where !toggle.isHittable { app.swipeUp() }
        XCTAssertTrue(toggle.isHittable)
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        captureStoreScreenshot(app, name: "other-week-setting")
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["课表"].tap()
        XCTAssertTrue(course.waitForExistence(timeout: 5))
        XCTAssertTrue(course.label.contains("教三楼 106"))
        XCTAssertTrue(course.label.contains("所选周不上课"))
        let programming = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "周三", "程序设计基础")).firstMatch
        XCTAssertTrue(programming.label.contains("实验中心 405"))
        let frame = programming.frame
        captureStoreScreenshot(app, name: "other-week-gray")
        app.buttons["下一周"].tap()
        captureStoreScreenshot(app, name: "other-week-active")
        XCTAssertTrue(course.exists)
        XCTAssertFalse(course.label.contains("所选周不上课"))
        XCTAssertTrue(programming.label.contains("教三楼 201"))
        XCTAssertEqual(programming.frame, frame)
    }

    @MainActor
    func testDemoEvaluation() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-restoreCampusSession", "NO", "-cloudSyncEnabled", "NO", "-AppleLanguages", "(zh-Hans)"]
        app.launchArguments.append("-simulateSlowEvaluation")
        app.launch()
        let account = app.textFields["login.studentID"]
        XCTAssertTrue(account.waitForExistence(timeout: 15))
        account.tap()
        guard enterReviewAccount(account) else { return }
        enterReviewPassword(in: app)
        app.buttons["我"].tap()
        guard app.buttons["演示账号"].waitForExistence(timeout: 5) else { XCTFail("Not in demo"); return }
        app.buttons["工具"].tap()
        func capture(_ name: String) {
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = "evaluation-" + name
            image.lifetime = .keepAlways
            add(image)
        }
        func tap(_ id: String) {
            let button = app.buttons[id].firstMatch
            if !button.waitForExistence(timeout: 2) { app.swipeUp() }
            XCTAssertTrue(button.waitForExistence(timeout: 5))
            if !button.isHittable { app.swipeUp() }
            button.tap()
        }
        tap("tools.evaluation")
        XCTAssertTrue(app.buttons["evaluation.batch"].firstMatch.waitForExistence(timeout: 5))
        capture("batches")
        tap("evaluation.batch")
        let teacher = "evaluation.course.陈老师"
        XCTAssertTrue(app.buttons[teacher].waitForExistence(timeout: 5))
        capture("courses")
        let row = app.buttons[teacher]
        let originalFrame = row.frame
        row.tap()
        let fetching = NSPredicate(format: "value == %@", "正在获取")
        let loading = XCTNSPredicateExpectation(predicate: fetching, object: row)
        XCTAssertEqual(XCTWaiter.wait(for: [loading], timeout: 2.5), .completed)
        XCTAssertEqual(row.frame, originalFrame)
        capture("loading")
        XCTAssertTrue(app.textFields["evaluation.score.0"].waitForExistence(timeout: 5))
        capture("form")
        for (index, score) in ["25", "36", "28"].enumerated() {
            let field = app.textFields["evaluation.score." + String(index)]
            field.tap()
            field.typeText(score)
        }
        tap("evaluation.save")
        XCTAssertTrue(app.staticTexts["已暂存，可重新打开问卷核对。"].waitForExistence(timeout: 5))
        tap(teacher)
        tap("evaluation.review")
        XCTAssertTrue(app.navigationBars["核对评价"].waitForExistence(timeout: 5))
        capture("review")
        tap("返回修改")
        let restoredScore = app.textFields["evaluation.score.0"]
        XCTAssertTrue(restoredScore.waitForExistence(timeout: 5))
        XCTAssertEqual(restoredScore.value as? String, "25")
        tap("evaluation.review")
        tap("evaluation.submit")
        app.alerts.buttons["取消"].tap()
        tap("evaluation.submit")
        app.alerts.buttons["确认提交"].tap()
        XCTAssertTrue(app.staticTexts["评价已提交，不可修改。"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons[teacher].isEnabled)
        capture("submitted")
    }

    @MainActor
    func testLibraryReturnKeepsServicesInLibrary() {
        let app = XCUIApplication()
        app.launchArguments += ["-restoreCampusSession", "NO", "-cloudSyncEnabled", "NO", "-AppleLanguages", "(zh-Hans)"]
        app.launch()
        let account = app.textFields["login.studentID"]
        XCTAssertTrue(account.waitForExistence(timeout: 15))
        account.tap()
        guard enterReviewAccount(account) else { return }
        enterReviewPassword(in: app)
        app.buttons["工具"].tap()

        let library = app.buttons["tools.library"]
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        library.doubleTap()
        let bar = app.navigationBars["图书馆"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.45))
        start.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.5)),
                    withVelocity: .slow, thenHoldForDuration: 0.6)
        XCTAssertTrue(bar.waitForExistence(timeout: 3))
        for title in ["即将到期", "预约与请求"] {
            let row = app.staticTexts[title].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            row.tap()
            let child = app.navigationBars[title]
            XCTAssertTrue(child.waitForExistence(timeout: 5))
            child.buttons.firstMatch.tap()
            XCTAssertTrue(bar.waitForExistence(timeout: 5))
        }
        start.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: 0.6)),
                    withVelocity: .fast, thenHoldForDuration: 0)
        app.buttons["tools.exams"].tap()
        let examsBar = app.navigationBars["考试安排"]
        XCTAssertTrue(examsBar.waitForExistence(timeout: 5))
        examsBar.buttons.firstMatch.tap()
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        XCTAssertTrue(library.isHittable)
        XCTAssertFalse(app.navigationBars["预约与请求"].exists)
        XCTAssertFalse(app.navigationBars["即将到期"].exists)
    }

    @MainActor
    func testCancelledToolReturnKeepsNavigationBar() {
        let app = XCUIApplication()
        app.launchArguments += ["-restoreCampusSession", "NO", "-cloudSyncEnabled", "NO", "-AppleLanguages", "(zh-Hans)"]
        app.launch()
        let account = app.textFields["login.studentID"]
        XCTAssertTrue(account.waitForExistence(timeout: 15))
        account.tap()
        guard enterReviewAccount(account) else { return }
        enterReviewPassword(in: app)
        app.buttons["工具"].tap()

        let exams = app.buttons["tools.exams"]
        XCTAssertTrue(exams.waitForExistence(timeout: 5))
        exams.doubleTap()
        let bar = app.navigationBars["考试安排"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        let ticket = app.buttons["exams.ticket"].firstMatch
        XCTAssertTrue(ticket.waitForExistence(timeout: 5))
        XCTAssertTrue(ticket.isHittable)
        ticket.tap()
        XCTAssertTrue(app.navigationBars["高等数学"].waitForExistence(timeout: 5))
        app.navigationBars["高等数学"].buttons.firstMatch.tap()
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.45))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.21, dy: 0.53))
        start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.6)
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "取消返回后的考试安排"
        capture.lifetime = .keepAlways
        add(capture)
        let back = bar.buttons.firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 3))
        XCTAssertTrue(back.isHittable)
        back.tap()
        XCTAssertTrue(exams.waitForExistence(timeout: 5))
        XCTAssertFalse(bar.exists)

        exams.tap()
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        start.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: 0.6)),
                    withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(exams.waitForExistence(timeout: 5))
        XCTAssertFalse(bar.exists)
    }

    @MainActor
    func testReviewLearningPlatforms() {
        let app = XCUIApplication()
        app.launchArguments += ["-restoreCampusSession", "NO", "-cloudSyncEnabled", "NO", "-AppleLanguages", "(zh-Hans)"]
        app.launch()
        let account = app.textFields["login.studentID"]
        XCTAssertTrue(account.waitForExistence(timeout: 15))
        account.tap()
        guard enterReviewAccount(account) else { return }
        enterReviewPassword(in: app)
        app.buttons["工具"].tap()
        for (id, title) in [("chaoxing", "超星任务"), ("zhihuishu", "智慧树"), ("weLearn", "WE Learn")] {
            let link = app.buttons["tools." + id]
            XCTAssertTrue(link.waitForExistence(timeout: 5))
            if !link.isHittable { app.buttons["tools.zhihuishu"].swipeLeft() }
            link.tap()
            let bar = app.navigationBars[title]
            XCTAssertTrue(bar.waitForExistence(timeout: 5))
            XCTAssertFalse(app.secureTextFields.allElementsBoundByIndex.contains { $0.isHittable })
            XCTAssertTrue(app.staticTexts[id == "weLearn" ? "Unit 3 Listening" : "期中测验"].waitForExistence(timeout: 5))
            app.buttons["刷新任务"].tap()
            XCTAssertTrue(app.staticTexts["示例任务已刷新"].waitForExistence(timeout: 5))
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = title
            shot.lifetime = .keepAlways
            add(shot)
            XCTAssertFalse(app.buttons["更多"].exists)
            bar.buttons.firstMatch.tap()
        }
        app.buttons["我"].tap()
        app.buttons["设置"].tap()
        let accountButton = app.buttons["learning.weLearn"]
        XCTAssertTrue(accountButton.waitForExistence(timeout: 5))
        accountButton.tap()
        app.buttons["退出登录"].tap()
        let settingsShot = XCTAttachment(screenshot: app.screenshot())
        settingsShot.name = "学习平台账号"
        settingsShot.lifetime = .keepAlways
        add(settingsShot)
        app.buttons["工具"].tap()
        XCTAssertTrue(app.buttons["tools.chaoxing"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["tools.weLearn"].exists)
        let toolsShot = XCTAttachment(screenshot: app.screenshot())
        toolsShot.name = "已登录的平台"
        toolsShot.lifetime = .keepAlways
        add(toolsShot)
        app.buttons["我"].tap()
        XCTAssertTrue(accountButton.waitForExistence(timeout: 5))
        accountButton.tap()
        app.buttons["工具"].tap()
        XCTAssertTrue(app.buttons["tools.weLearn"].waitForExistence(timeout: 5))
        app.buttons["我"].tap()
        app.navigationBars["设置"].buttons.firstMatch.tap()
        openPrivacySettings(app)
        app.buttons["privacy.keychain"].tap()
        let learning = app.switches["review.learningSync"]
        XCTAssertTrue(learning.waitForExistence(timeout: 5))
        if !learning.isHittable { app.swipeUp() }
        XCTAssertEqual(learning.value as? String, "0")
        learning.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertEqual(learning.value as? String, "1")
    }

    @MainActor
    func testCampusCardSummary() {
        let app = XCUIApplication()
        app.launchArguments += ["-restoreCampusSession", "NO", "-cloudSyncEnabled", "NO", "-AppleLanguages", "(zh-Hans)"]
        app.launch()
        let account = app.textFields["login.studentID"]
        XCTAssertTrue(account.waitForExistence(timeout: 15))
        account.tap()
        guard enterReviewAccount(account) else { return }
        enterReviewPassword(in: app, submitWithKeyboard: true)
        app.buttons["工具"].tap()
        let card = app.buttons["tools.campusCard"]
        XCTAssertTrue(app.buttons["tools.grades"].waitForExistence(timeout: 5))
        app.swipeUp()
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        captureStoreScreenshot(app, name: "Campus card entry")
        card.tap()
        XCTAssertTrue(app.staticTexts["校园卡余额"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["电费余额（估算）"].exists)
        captureStoreScreenshot(app, name: "Campus card summary")

        func tap(_ name: String) {
            let button = app.buttons[name].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 5))
            button.tap()
        }
        XCTAssertTrue(app.staticTexts["card.defaultBadge"].exists)
        tap("card.chooseRoom")
        let done = app.buttons["card.done"].firstMatch
        XCTAssertTrue(app.buttons["照明"].waitForExistence(timeout: 5))
        let top = done.frame.minY
        tap("空调")
        XCTAssertEqual(done.frame.minY, top, accuracy: 2)
        captureStoreScreenshot(app, name: "Meter choices")
        tap("card.done")
        let addresses = app.staticTexts.matching(identifier: "card.address")
        XCTAssertTrue(addresses.element(boundBy: 1).waitForExistence(timeout: 5))
        XCTAssertEqual(addresses.count, 2)
        XCTAssertTrue(addresses.element(boundBy: 0).label.contains("照明"))
        XCTAssertTrue(addresses.element(boundBy: 1).label.contains("空调"))
        XCTAssertEqual(app.staticTexts.matching(identifier: "card.defaultBadge").count, 1)
        captureStoreScreenshot(app, name: "Selected meter")

        tap("card.chooseRoom")
        tap("card.swap")
        tap("card.done")
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 4))
        captureStoreScreenshot(app, name: "Confirm default")
        app.alerts.buttons["设为默认"].firstMatch.tap()
        XCTAssertTrue(app.buttons["card.chooseRoom"].waitForExistence(timeout: 4))
        XCTAssertTrue(addresses.element(boundBy: 0).label.contains("空调"))
        tap("card.chooseRoom")
        tap("照明")
        tap("card.anotherRoom")
        let search = app.textFields["card.roomSearch"]
        XCTAssertTrue(search.waitForExistence(timeout: 4))
        search.tap()
        search.typeText("303")
        XCTAssertFalse(app.buttons["301"].exists)
        tap("card.clearSearch")
        XCTAssertTrue(app.buttons["301"].waitForExistence(timeout: 3))
        tap("303")
        tap("综合用电")
        tap("card.done")
        XCTAssertTrue(app.buttons["card.chooseRoom"].waitForExistence(timeout: 4))
        XCTAssertTrue(addresses.element(boundBy: 0).label.contains("302"))
        XCTAssertTrue(addresses.element(boundBy: 1).label.contains("303"))
        captureStoreScreenshot(app, name: "Two rooms")
        tap("card.chooseRoom")
        tap("综合用电")
        tap("card.done")
        XCTAssertTrue(addresses.element(boundBy: 1).waitForNonExistence(timeout: 5))
        XCTAssertTrue(addresses.firstMatch.label.contains("空调"))
    }

    @MainActor
    func testGroupedToolsExcludeToken() {
        let app = XCUIApplication()
        app.launchArguments += ["-restoreCampusSession", "NO", "-cloudSyncEnabled", "NO", "-AppleLanguages", "(zh-Hans)"]
        app.launch()
        let account = app.textFields["login.studentID"]
        XCTAssertTrue(account.waitForExistence(timeout: 15))
        account.tap()
        guard enterReviewAccount(account) else { return }
        enterReviewPassword(in: app)
        app.buttons["工具"].tap()

        let token = app.buttons["tools.token"]
        XCTAssertFalse(app.buttons["tools.filter"].exists)
        XCTAssertFalse(app.buttons["tools.settings"].exists)
        XCTAssertFalse(app.searchFields["tools.search"].exists)
        XCTAssertTrue(app.staticTexts["教务"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["校园服务"].exists)
        XCTAssertTrue(app.staticTexts["校园生活"].exists)
        XCTAssertFalse(token.exists)
        XCTAssertFalse(app.buttons["登录学校账号"].exists)
        XCTAssertTrue(app.buttons["tools.chaoxing"].exists)
        XCTAssertTrue(app.buttons["tools.laundry"].exists)
        let grades = app.buttons["tools.grades"]
        let exams = app.buttons["tools.exams"]
        XCTAssertTrue(grades.waitForExistence(timeout: 5))
        let initial = grades.frame
        let target = exams.frame
        grades.press(forDuration: 1.3, thenDragTo: exams)
        let done = app.buttons["tools.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 3))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Tools after reordering"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        XCTAssertTrue(grades.wait(for: \.frame, toEqual: target, timeout: 4))
        grades.press(forDuration: 0.8, thenDragTo: exams)
        XCTAssertTrue(grades.wait(for: \.frame, toEqual: initial, timeout: 4))
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 3))
        // The card should stop rotating, even if the grid stays on screen.
        let restingCard = grades.screenshot().pngRepresentation
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertTrue(restingCard == grades.screenshot().pngRepresentation)
        grades.tap()
        XCTAssertTrue(app.navigationBars["课程成绩"].waitForExistence(timeout: 5))
    }
    #endif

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

    #if os(iOS)
    @MainActor
    func testAccountScopedServiceEntry() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(zh-Hans)"]
        app.launch()
        let tools = app.buttons["工具"]
        guard tools.waitForExistence(timeout: 12) else { throw XCTSkip("需要已登录的校园账号") }
        tools.tap()
        let entry = app.buttons["tools.laundry"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        if !entry.isHittable { app.swipeUp() }
        entry.tap()
        XCTAssertTrue(app.navigationBars["饮水洗衣"].waitForExistence(timeout: 5))
        let scan = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "扫码用机")).firstMatch
        XCTAssertTrue(scan.waitForExistence(timeout: 5))
        // Stop before opening a camera, signing in to another service or placing an order.
        let page = XCTAttachment(screenshot: app.screenshot())
        page.name = "ServiceEntry"
        page.lifetime = .keepAlways
        add(page)
    }

    @MainActor
    func testSecuritySettingsKeepTokenHidden() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(zh-Hans)"]
        app.launch()
        guard app.buttons["我"].waitForExistence(timeout: 12) else {
            throw XCTSkip("需要已登录的校园账号")
        }
        app.buttons["我"].tap()
        let settings = app.buttons["设置"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        let passkey = app.buttons["学校通行密钥"]
        XCTAssertTrue(passkey.waitForExistence(timeout: 5))
        passkey.tap()
        let title = app.navigationBars["学校通行密钥"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["登记静默登录密钥"].exists || app.buttons["重新登记静默密钥"].exists)
        let keyPage = XCTAttachment(screenshot: app.screenshot())
        keyPage.name = "PasskeySettings"
        keyPage.lifetime = .keepAlways
        add(keyPage)
        title.buttons.firstMatch.tap()
        let token = app.buttons["安全令牌（OTP）"]
        XCTAssertTrue(token.waitForExistence(timeout: 5))
        token.tap()
        XCTAssertTrue(app.navigationBars["安全令牌"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["token.dots"].waitForExistence(timeout: 3) || app.buttons["配置安全令牌"].exists)
        XCTAssertFalse(app.buttons["token.copy"].exists)
        let tokenPage = XCTAttachment(screenshot: app.screenshot())
        tokenPage.name = "TokenSettings"
        tokenPage.lifetime = .keepAlways
        add(tokenPage)
    }
    #endif

    @MainActor
    func testReviewSecurityAndSettingsFlow() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-restoreCampusSession", "NO", "-cloudSyncEnabled", "NO", "-AppleLanguages", "(zh-Hans)"]
        app.launch()
        let account = app.textFields["login.studentID"]
        XCTAssertTrue(account.waitForExistence(timeout: 15))
        account.tap()
        guard enterReviewAccount(account) else { return }
        let password = app.secureTextFields["login.password"]
        password.tap()
        password.typeText("FiveEggsReview2026")
        let agreement = app.buttons["同意用户服务协议及隐私政策"]
        if agreement.exists && agreement.value as? String != "已勾选" { agreement.tap() }
        app.buttons["login.submit"].tap()
        XCTAssertTrue(app.buttons["我"].waitForExistence(timeout: 10))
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
        guard enterReviewAccount(account) else { return }
        let password = app.secureTextFields["login.password"]
        password.tap()
        password.typeText("FiveEggsReview2026")
        let agreement = app.buttons["同意用户服务协议及隐私政策"]
        if agreement.exists && agreement.value as? String != "已勾选" { agreement.tap() }
        app.buttons["login.submit"].tap()
        XCTAssertTrue(app.buttons["我"].waitForExistence(timeout: 10))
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
